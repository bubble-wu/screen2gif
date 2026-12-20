#!/usr/bin/env bash
# Check that the release tag, the CLI version, and the app's Info.plist agree.
#
# Usage: verify-release-version.sh [tag]
# Tag defaults to GITHUB_REF_NAME. Run this before building so a mismatched
# release cannot publish an app whose version differs from its tag.
set -euo pipefail
cd "$(dirname "$0")/../.."

tag="${1:-${GITHUB_REF_NAME:-}}"
if [ -z "$tag" ]; then
  echo "error: release tag is missing (pass it as an argument or set GITHUB_REF_NAME)" >&2
  exit 1
fi
case "$tag" in
  v[0-9]*) ;;
  *)
    echo "error: release tag must start with v, got '$tag'" >&2
    exit 1
    ;;
esac
version="${tag#v}"

cli_version="$(./bin/screen2gif --version)"
plist_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' native/Info.plist)"

if [ "$cli_version" != "$version" ]; then
  echo "error: tag $tag does not match CLI version $cli_version" >&2
  exit 1
fi
if [ "$plist_version" != "$version" ]; then
  echo "error: tag $tag does not match Info.plist version $plist_version" >&2
  exit 1
fi
echo "Tag $tag matches CLI $cli_version and Info.plist $plist_version."
