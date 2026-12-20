# 发布签名与验收

[开发与构建](development.md) · [首次打开](macos-app.md#下载与首次打开)

## 当前发布路径

`test.yml` 和 `release.yml` 共用 `native/ci/` 的签名脚本。正式发布使用仓库指定的自签名证书 `screen2gif Dev`。这条路径未接入 Apple 公证。已有 Release 的签名情况需检查相应安装包。

| Actions 密钥 | 回归检查 | 正式发版 |
| --- | --- | --- |
| 都未设置 | 允许 ad-hoc 签名 | 构建前失败 |
| 只设置一项 | 失败 | 失败 |
| 两项齐备 | 校验证书指纹和应用签名 | 同样校验，且只上传已核对的 DMG 和校验文件 |

`SCREEN2GIF_CERTIFICATE` 是含私钥的 PKCS#12 文件的 Base64 编码，`SCREEN2GIF_CERTIFICATE_PASSWORD` 为导出密码。二者只传给导入步骤。请勿将私钥或编码内容写入仓库、日志或临时文本文件。

导入和清理脚本仅供 [GitHub 托管的运行器](https://docs.github.com/en/actions/reference/workflows-and-actions/variables) 使用。导入脚本在修改信任设置前核对证书指纹，构建时使用该指纹选择身份。启用 `SCREEN2GIF_SIGNING_REQUIRED=1` 后，缺少身份会终止构建。签名检查要求指定要求（DR）基于证书，禁止退回 ad-hoc。清理步骤在失败时也会执行。

## 发布前检查

在仓库根目录运行以下命令。将 `tag` 设成准备发布的实际版本。

```sh
tag=v1.7.1
bash native/ci/verify-release-version.sh "$tag"
npm test
npm run test:native
```

在已配置签名身份的构建机上继续检查。若同名安装包已存在，先将旧包与校验文件归档。

```sh
export SCREEN2GIF_SIGNING_REQUIRED=1
./native/build.sh
bash native/ci/verify-signature.sh
./native/package-dmg.sh
bash native/ci/verify-release-assets.sh "${tag#v}"
```

1. 核对版本与架构。校验脚本逐字比对 DMG 的 SHA-256 和文件名，验证磁盘映像，生成 `SHA256SUMS.txt`。
2. 在未安装过应用的 Mac 上下载发布包，检查首次打开、录屏授权和录制导出。再从上一版升级，检查录屏权限是否保留。
3. 在发布说明中明确签名方式和公证状态。单独通过 `codesign --verify` 不能证明已通过 Gatekeeper 或 Apple 公证。

## 迁移至 Developer ID

以下为后续迁移清单。当前自签名流程不支持直接换入 Developer ID 证书。

1. 准备有效的 **Developer ID Application** 身份和独立的公证凭据。保持测试证书与发行证书分离，限制发行凭据仅在受保护的发布环境使用。
2. 在发布工作流中为 Developer ID 提供独立导入路径，使用 Apple 证书链。不要把 Developer ID 证书添加为自签名信任根。同步调整预期签名身份、指纹和验证条件。
3. 为应用及内嵌可执行文件配置 Hardened Runtime 和安全时间戳，按从内到外的顺序签名。检查录屏、快捷键及 CLI 调用，完成打包并签署 DMG。
4. 在有公证凭据的构建机上，使用已配置的 `notarytool` 钥匙串配置文件。先将 `dmg` 设为实际文件路径，`profile` 设为配置文件名。

```sh
xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
```

仅当结果为 `Accepted` 时继续。若申请未通过，使用提交 ID 获取公证日志并排查。

```sh
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
```

装订票据会改变文件内容。重新生成校验文件并再次运行产物检查，然后在另一台 Mac 上验证下载、离线首次启动与应用升级。完整要求见 [Apple 公证文档](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。
