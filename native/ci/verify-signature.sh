#!/usr/bin/env bash
# Verify the built app's code signature.
#
# Regression runs allow an ad-hoc signature when no signing secrets exist.
# Release runs set SCREEN2GIF_SIGNING_REQUIRED=1 and must fail on any ad-hoc,
# missing, or wrong-identity signature.
set -euo pipefail

APP="${1:-native/build/screen2gif.app}"
required="${SCREEN2GIF_SIGNING_REQUIRED:-0}"
identity="screen2gif Dev"

if [ ! -d "$APP" ]; then
  echo "error: app bundle not found: $APP" >&2
  exit 1
fi

details="$(codesign -dvv "$APP" 2>&1)" || details_status=$?
details_status="${details_status:-0}"
requirement="$(codesign -d -r- "$APP" 2>&1)" || requirement_status=$?
requirement_status="${requirement_status:-0}"

echo "---- codesign -dvv ----"
printf '%s\n' "$details"
echo "---- codesign -d -r- ----"
printf '%s\n' "$requirement"

if [ "$details_status" -ne 0 ]; then
  echo "error: codesign -dvv failed" >&2
  exit "$details_status"
fi
if [ "$requirement_status" -ne 0 ]; then
  echo "error: codesign -d -r- failed" >&2
  exit "$requirement_status"
fi
codesign --verify --strict "$APP"

if [ "$required" = 0 ]; then
  echo "Signing is not required; an ad-hoc signature is acceptable."
  exit 0
fi

if ! grep -Fxq "Authority=$identity" <<< "$details"; then
  echo "error: signing is required but the app is not signed by $identity" >&2
  exit 1
fi
case "$details" in
  *"Signature=adhoc"*)
    echo "error: signing is required but the app is ad-hoc signed" >&2
    exit 1
    ;;
esac
case "$requirement" in
  *cdhash*)
    echo "error: designated requirement is still based on cdhash" >&2
    exit 1
    ;;
esac
case "$requirement" in
  *certificate*) ;;
  *)
    echo "error: designated requirement is not based on the certificate" >&2
    exit 1
    ;;
esac
echo "Signed by $identity with a certificate designated requirement."
