#!/usr/bin/env bash
# Selects the pinned Xcode and fails early if it would not embed the required iOS SDK.
# App Store Connect requires the iOS 27 SDK or later for uploads from April 2027 (ITMS-90725):
# https://developer.apple.com/app-store/submitting/
#   XCODE_VERSION=27.1 MIN_IOS_SDK=27 bash scripts/xcode-preflight.sh
# The GitHub runner label must have that Xcode installed (`runs-on: xcode-27`; `macos-26` has only Xcode 26).
set -euo pipefail
XCODE_VERSION="${XCODE_VERSION:-27.1}"
MIN_IOS_SDK="${MIN_IOS_SDK:-27}"

apps_dir="${XCODE_APPS_DIR:-/Applications}"   # override only for testing this script
app="$apps_dir/Xcode_${XCODE_VERSION}.app"
if [ ! -d "$app" ]; then
  echo "::error::Xcode ${XCODE_VERSION} is not installed on this runner (${RUNNER_OS:-?} ${ImageOS:-?} ${ImageVersion:-?}). Installed:"
  ls -d "$apps_dir"/Xcode*.app 2>/dev/null || true
  exit 1
fi
sudo xcode-select -s "$app/Contents/Developer"

echo "Runner image: ${ImageOS:-unknown} ${ImageVersion:-unknown}"
echo "xcode-select: $(xcode-select -p)"
xcodebuild -version
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iPhoneOS SDK: $sdk ($(xcrun --sdk iphoneos --show-sdk-path))"

if ! [[ "$sdk" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "::error::Could not read the iPhoneOS SDK version (got '$sdk')."
  exit 1
fi
if [ "${sdk%%.*}" -lt "$MIN_IOS_SDK" ]; then
  echo "::error::iPhoneOS SDK $sdk is older than $MIN_IOS_SDK: App Store Connect requires the iOS $MIN_IOS_SDK SDK (ITMS-90725)."
  exit 1
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Xcode $(xcodebuild -version | head -1 | awk '{print $2}') · iPhoneOS SDK $sdk · ${ImageOS:-} ${ImageVersion:-}" >>"$GITHUB_STEP_SUMMARY"
fi
