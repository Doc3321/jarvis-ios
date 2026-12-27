#!/bin/bash
# An unsigned archive carries no entitlements, and the export copies them from the archive's signature. This gives the
# app and each extension an ad-hoc signature with its own entitlements; the export replaces it with the real one.
set -euo pipefail
APP=$(ls -d "$1"/Products/Applications/*.app)
sign() { # bundle, entitlements file
  sed "s/\$(JARVIS_HOST)/$JARVIS_HOST/g" "$2" > build/entitlements.plist
  plutil -lint build/entitlements.plist
  if grep -q '\$(' build/entitlements.plist; then echo "unexpanded variable in $2"; exit 1; fi
  codesign --force --sign - --entitlements build/entitlements.plist --generate-entitlement-der "$1"
}
if [ -d "$APP/Frameworks" ]; then for f in "$APP"/Frameworks/*; do codesign --force --sign - "$f"; done; fi
for x in "$APP"/PlugIns/*.appex; do
  case $(basename "$x" .appex) in
    JarvisWidgets) sign "$x" Widgets/JarvisWidgets.entitlements ;;
    JarvisShare) sign "$x" ShareExtension/JarvisShare.entitlements ;;
    *) echo "no entitlements known for $x"; exit 1 ;;
  esac
done
sign "$APP" Jarvis/Jarvis.entitlements
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q aps-environment || { echo "entitlements missing after signing"; exit 1; }
