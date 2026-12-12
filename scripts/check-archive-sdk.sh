#!/usr/bin/env bash
# Reads the SDK the main app inside an .xcarchive was built with and fails if it is older than MIN_IOS_SDK.
# Run between `xcodebuild archive` and the upload, so a wrong SDK never reaches App Store Connect.
#   MIN_IOS_SDK=27 bash scripts/check-archive-sdk.sh build/App.xcarchive
set -euo pipefail
archive="${1:?usage: check-archive-sdk.sh <path.xcarchive>}"
MIN_IOS_SDK="${MIN_IOS_SDK:-27}"

app="$(find "$archive/Products/Applications" -maxdepth 1 -name '*.app' -print -quit 2>/dev/null || true)"
[ -n "$app" ] || { echo "::error::No .app in $archive/Products/Applications"; exit 1; }
plist="$app/Info.plist"
plistbuddy="${PLISTBUDDY:-/usr/libexec/PlistBuddy}"   # override only for testing this script
read_key() { "$plistbuddy" -c "Print :$1" "$plist" 2>/dev/null || echo "?"; }

sdk_name="$(read_key DTSDKName)"            # e.g. iphoneos27.1
platform_version="$(read_key DTPlatformVersion)"
xcode="$(read_key DTXcode)"                 # e.g. 2710
xcode_build="$(read_key DTXcodeBuild)"
min_os="$(read_key MinimumOSVersion)"
echo "Archived app: $(basename "$app")"
echo "  DTSDKName=$sdk_name DTPlatformVersion=$platform_version DTXcode=$xcode DTXcodeBuild=$xcode_build MinimumOSVersion=$min_os"

case "$sdk_name" in
  iphoneos[0-9]*) major="${sdk_name#iphoneos}"; major="${major%%.*}" ;;
  *) echo "::error::Unexpected DTSDKName '$sdk_name' in $plist"; exit 1 ;;
esac
[[ "$major" =~ ^[0-9]+$ ]] || { echo "::error::Unexpected DTSDKName '$sdk_name' in $plist"; exit 1; }
if [ "$major" -lt "$MIN_IOS_SDK" ]; then
  echo "::error::$(basename "$app") was built with $sdk_name; App Store Connect requires the iOS $MIN_IOS_SDK SDK (ITMS-90725)."
  exit 1
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "Archive: $(basename "$app") built with $sdk_name (Xcode $xcode, $xcode_build), minimum iOS $min_os" >>"$GITHUB_STEP_SUMMARY"
fi
