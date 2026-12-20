#!/usr/bin/env bash
# Import the screen2gif signing identity into a temporary keychain.
#
# Shared by the regression and release workflows. Set
# SCREEN2GIF_SIGNING_REQUIRED=1 for a release: missing or incomplete secrets are
# then a hard failure, so a release can never fall back to an ad-hoc build.
set -euo pipefail
umask 077

required="${SCREEN2GIF_SIGNING_REQUIRED:-0}"
identity="screen2gif Dev"
expected_sha1="AF04BDEC1C92AEE72BAD366E615B4D0703C90D9C"

cert_set=0
pass_set=0
if [ -n "${SCREEN2GIF_CERTIFICATE:-}" ]; then
  cert_set=1
fi
if [ -n "${SCREEN2GIF_CERTIFICATE_PASSWORD:-}" ]; then
  pass_set=1
fi

if [ "$cert_set" -eq 0 ] && [ "$pass_set" -eq 0 ]; then
  if [ "$required" != 0 ]; then
    echo "error: SCREEN2GIF_CERTIFICATE and SCREEN2GIF_CERTIFICATE_PASSWORD are required for a release; refusing to build an ad-hoc release" >&2
    exit 1
  fi
  echo "SCREEN2GIF_CERTIFICATE and SCREEN2GIF_CERTIFICATE_PASSWORD are not set; native/build.sh will ad-hoc sign."
  exit 0
fi
if [ "$cert_set" -eq 0 ] || [ "$pass_set" -eq 0 ]; then
  echo "error: SCREEN2GIF_CERTIFICATE and SCREEN2GIF_CERTIFICATE_PASSWORD must both be set to sign" >&2
  exit 1
fi

# Never mutate a developer's keychain or trust settings.
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted || -z "${RUNNER_TEMP:-}" || -z "${GITHUB_ENV:-}" ]]; then
  echo "error: certificate import requires an ephemeral GitHub-hosted runner" >&2
  exit 1
fi
KEYCHAIN="$RUNNER_TEMP/screen2gif-signing.keychain-db"
P12="$RUNNER_TEMP/screen2gif-signing.p12"
CERT_PEM="$RUNNER_TEMP/screen2gif-signing.pem"
KEYCHAIN_PASSWORD="$(uuidgen)"
trap 'rm -f "$P12"' EXIT

if ! printf '%s' "$SCREEN2GIF_CERTIFICATE" | tr -d '[:space:]' | base64 --decode -o "$P12"; then
  printf '%s' "$SCREEN2GIF_CERTIFICATE" | tr -d '[:space:]' | base64 -D > "$P12"
fi
chmod 600 "$P12"
if [ ! -s "$P12" ]; then
  echo "error: decoded PKCS#12 is empty" >&2
  exit 1
fi

security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$P12" \
  -k "$KEYCHAIN" \
  -P "$SCREEN2GIF_CERTIFICATE_PASSWORD" \
  -f pkcs12 \
  -A \
  -T /usr/bin/codesign \
  -T /usr/bin/security
# Partition list is what lets codesign use the key with no prompt.
security set-key-partition-list \
  -S apple-tool:,apple:,codesign: \
  -s \
  -k "$KEYCHAIN_PASSWORD" \
  "$KEYCHAIN" >/dev/null

unset SCREEN2GIF_CERTIFICATE SCREEN2GIF_CERTIFICATE_PASSWORD KEYCHAIN_PASSWORD
rm -f "$P12"

# Name match only: an untrusted self-signed cert is omitted from
# `find-identity -v`, which is the check native/build.sh uses.
imported="$(security find-identity -p codesigning "$KEYCHAIN" 2>&1 || true)"
echo "Identities in the temporary keychain (trust not applied yet):"
printf '%s\n' "$imported"
case "$imported" in
  *"$identity"*) ;;
  *)
    echo "error: temporary keychain has no $identity identity" >&2
    exit 1
    ;;
esac

security find-certificate -c "$identity" -p "$KEYCHAIN" > "$CERT_PEM"
chmod 600 "$CERT_PEM"
if ! grep -q "BEGIN CERTIFICATE" "$CERT_PEM"; then
  echo "error: could not export the $identity certificate" >&2
  exit 1
fi

fingerprint="$(openssl x509 -in "$CERT_PEM" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':' | tr '[:lower:]' '[:upper:]')"
if [ "$fingerprint" != "$expected_sha1" ]; then
  echo "error: unexpected signing certificate; refusing to trust it" >&2
  exit 1
fi

# Self-signed certs stay CSSMERR_TP_NOT_TRUSTED until trusted for the
# codeSign policy, so codesign and find-identity -v ignore them.
# Hosted runners sometimes refuse the trust change until the admin
# right allows it; that change lives only on this ephemeral machine.
trust_cert() {
  sudo -n security add-trusted-cert -d -r trustRoot -p codeSign \
    -k /Library/Keychains/System.keychain "$CERT_PEM"
}
if ! trust_cert; then
  echo "Allowing the admin trust-settings change for this runner."
  sudo -n security authorizationdb write com.apple.trust-settings.admin allow
  trust_cert
fi

current_list="$(security list-keychains -d user)"
search_list=("$KEYCHAIN")
while IFS= read -r keychain; do
  [ -n "$keychain" ] || continue
  keychain="$(printf '%s' "$keychain" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')"
  [ -n "$keychain" ] || continue
  if [ "$keychain" = "$KEYCHAIN" ]; then
    continue
  fi
  search_list+=("$keychain")
done <<< "$current_list"
security list-keychains -d user -s "${search_list[@]}"
# codesign consults the default keychain as well as the search list.
original_default="$(security default-keychain | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')"
printf '%s\n' "$original_default" > "$RUNNER_TEMP/screen2gif-original-keychain.txt"
security default-keychain -s "$KEYCHAIN"
echo "Keychain search list:"
security list-keychains -d user

echo "Valid code signing identities:"
valid="$(security find-identity -v -p codesigning 2>&1 || true)"
printf '%s\n' "$valid"
case "$valid" in
  *"$identity"*) ;;
  *)
    echo "error: $identity is not a valid codesigning identity after trusting the certificate" >&2
    exit 1
    ;;
esac
if ! printf '%s' "$valid" | grep -Fiq -- "$expected_sha1"; then
  echo "error: valid identity is not the expected $identity certificate" >&2
  exit 1
fi
echo "$identity is a valid codesigning identity."
printf 'SCREEN2GIF_SIGNING_REQUIRED=1\nSCREEN2GIF_SIGNING_IDENTITY=%s\n' "$expected_sha1" >> "$GITHUB_ENV"
