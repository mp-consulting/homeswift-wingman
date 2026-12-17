#!/bin/sh
# Builds "Homeswift Wingman.app" (Mac Catalyst) from project.yml with XcodeGen and xcodebuild.
#   Scripts/build.sh               -> ~/Library/Caches/HomeswiftWingman/dist/Homeswift Wingman.app
#   Scripts/build.sh --install     -> also copies it to ~/Applications and relaunches it
#   Scripts/build.sh --unsigned    -> compile only, no signing (the app cannot use HomeKit then)
# Signing is Xcode's automatic signing with an Apple Development certificate: HomeKit is an ADP-only capability
# (developer.apple.com, "Supported capabilities (macOS)"), so a Developer ID build cannot carry it and a
# notarized Developer ID app has no HomeKit. PROVISION=1 lets Xcode register the App ID, this Mac and the
# development profile on the team's account (-allowProvisioningUpdates), and builds for this Mac to do so.
# Build output lives outside the repo: files in Documents carry Finder metadata, which codesign refuses.
set -eu
cd "$(dirname "$0")/.."

CACHE="$HOME/Library/Caches/HomeswiftWingman"
APP="$CACHE/dist/Homeswift Wingman.app"

xcodegen generate --quiet
# XcodeGen writes nested target attributes as a quoted string; Xcode reads SystemCapabilities only as a dictionary.
sed -i '' 's/SystemCapabilities = ".*";/SystemCapabilities = { com.apple.HomeKit = { enabled = 1; }; };/' \
    HomeswiftWingman.xcodeproj/project.pbxproj

SIGNING=""
case "${1:-}" in
--unsigned) SIGNING="CODE_SIGNING_ALLOWED=NO" ;;
esac
PROVISIONING=""
[ "${PROVISION:-}" = 1 ] && PROVISIONING="-allowProvisioningUpdates -allowProvisioningDeviceRegistration"

# Any Mac rather than this one: a runner older than the deployment target can still compile the app. Provisioning
# targets this Mac, because Xcode registers a device only for a specific destination, never for a generic one.
DESTINATION='generic/platform=macOS,variant=Mac Catalyst'
[ "${PROVISION:-}" = 1 ] && DESTINATION='platform=macOS,variant=Mac Catalyst'
xcodebuild -project HomeswiftWingman.xcodeproj -scheme HomeswiftWingman -configuration "${CONFIGURATION:-Debug}" \
    -destination "$DESTINATION" -derivedDataPath "$CACHE/build" $PROVISIONING \
    $SIGNING -quiet build

BUILT="$CACHE/build/Build/Products/${CONFIGURATION:-Debug}-maccatalyst/Homeswift Wingman.app"
rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
ditto "$BUILT" "$APP"
[ -n "$SIGNING" ] || codesign --verify --strict --deep "$APP"
echo "Built $APP"
[ -n "$SIGNING" ] || codesign -d --entitlements :- "$APP" 2>/dev/null | grep -A1 homekit || true

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/Homeswift Wingman.app"
    pkill -f 'Wingman[.]app/Contents/MacOS/' 2>/dev/null && sleep 1 || true
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
