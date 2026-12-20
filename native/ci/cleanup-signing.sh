#!/usr/bin/env bash
# Remove the temporary signing keychain created by import-signing-cert.sh.
# Always run this with `if: always()` so a failed build still cleans up.
set +e

if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted || -z "${RUNNER_TEMP:-}" ]]; then
  echo "Skipping cleanup outside a GitHub-hosted runner."
  exit 0
fi
tmp="$RUNNER_TEMP"
# security can wait forever on a GUI authorization dialog. The alarm
# survives exec, so a stuck command is killed instead of holding the runner.
bounded() {
  perl -e 'alarm shift; exec @ARGV' 20 "$@"
}
keychain="$tmp/screen2gif-signing.keychain-db"
p12="$tmp/screen2gif-signing.p12"
pem="$tmp/screen2gif-signing.pem"
marker="$tmp/screen2gif-original-keychain.txt"
if [ -f "$marker" ]; then
  original="$(sed -n '1p' "$marker")"
  if [ -n "$original" ]; then
    bounded security default-keychain -s "$original" || echo "warning: could not restore the default keychain"
  fi
  rm -f "$marker"
fi
if [ -f "$keychain" ]; then
  bounded security delete-keychain "$keychain" || echo "warning: could not delete the temporary keychain"
fi
# The runner disk is discarded. Do not touch the system trust store here:
# remove-trusted-cert and delete-certificate wait on an admin dialog.
rm -f "$p12" "$pem"
exit 0
