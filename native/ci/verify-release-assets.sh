#!/usr/bin/env bash
# Verify the packaged release assets before upload.
#
# Usage: verify-release-assets.sh [version]
# Version defaults to GITHUB_REF_NAME minus the leading v. The script checks
# that exactly one DMG exists with the expected name, its checksum file matches,
# the image is valid, and writes SHA256SUMS.txt for the release.
set -euo pipefail
cd "$(dirname "$0")/../.."

version="${1:-}"
if [ -z "$version" ]; then
  tag="${GITHUB_REF_NAME:-}"
  case "$tag" in
    v*) version="${tag#v}" ;;
    *)
      echo "error: version is missing (pass it as an argument or set GITHUB_REF_NAME=vX.Y.Z)" >&2
      exit 1
      ;;
  esac
fi

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid release version: $version" >&2; exit 1; }
build_dir="${S2G_BUILD_DIR:-native/build}"
shopt -s nullglob
dmg_files=("$build_dir"/screen2gif-v"$version"-macOS-*.dmg)
if [ "${#dmg_files[@]}" -ne 1 ]; then
  echo "error: expected exactly one $build_dir/screen2gif-v$version-macOS-*.dmg, found ${#dmg_files[@]}" >&2
  exit 1
fi
dmg="${dmg_files[0]}"
checksum="$dmg.sha256"
case "${dmg##*-}" in
  arm64.dmg|x86_64.dmg|universal.dmg) ;;
  *) echo "Unexpected architecture: $dmg" >&2; exit 1 ;;
esac
if [ ! -s "$dmg" ] || [ -L "$dmg" ] || [ ! -f "$checksum" ] || [ -L "$checksum" ]; then
  echo "error: missing checksum file $checksum" >&2
  exit 1
fi

echo "Verifying $(basename "$dmg")"
# shasum -c alone also accepts a valid checksum for a different file.
expected="$(cd "$build_dir" && shasum -a 256 "$(basename "$dmg")")"
if ! printf '%s\n' "$expected" | cmp -s - "$checksum"; then
  echo "error: checksum must match the current DMG and its exact name" >&2
  exit 1
fi
hdiutil verify -quiet "$dmg"

printf '%s\n' "$expected" > "$build_dir/SHA256SUMS.txt"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'dmg=%s\n' "$dmg" >> "$GITHUB_OUTPUT"
fi
echo "Release assets are complete: $(basename "$dmg"), $(basename "$checksum"), SHA256SUMS.txt"
