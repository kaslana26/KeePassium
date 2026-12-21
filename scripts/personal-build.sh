#!/bin/bash
#
# Personal build of KeePassium Pro, signed with YOUR OWN Apple ID.
#
# KeePassium's README allows building a personal premium copy from source.
# The "KeePassium Pro" target is the upstream prepaid edition, in which all
# premium features are unlocked natively; nothing here touches that logic.
#
# What this script changes (in your local checkout only):
#   * the app's IDs (bundle IDs, app group) so they belong to your Apple ID
#     instead of the official developer's;
#   * the signing team, set to your own;
#   * capabilities a free Apple ID cannot sign are removed: iCloud container,
#     Associated Domains and (unless you pass --paid) the system-wide
#     AutoFill provider.
#
# Usage (from the project folder):
#   scripts/personal-build.sh mac            build and install the Mac app
#   scripts/personal-build.sh ios            build and install on a connected iPhone/iPad
#   scripts/personal-build.sh prepare        only apply the changes, then use Xcode yourself
#   scripts/personal-build.sh update         get the newest KeePassium source (then build again)
#   add --universal to make the Mac app run on both Apple Silicon and Intel Macs
#   add --paid if your Apple ID is in the paid Apple Developer Program
#   (keeps system-wide AutoFill).
#   Set TEAM_ID=XXXXXXXXXX to pick a team yourself.

set -euo pipefail

ACTION="${1:-mac}"
PAID=0
MAC_ARCHS="$(uname -m)"
for arg in "$@"; do
    [ "$arg" = "--paid" ] && PAID=1
    [ "$arg" = "--universal" ] && MAC_ARCHS="arm64 x86_64"
done

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

say()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

if [ "$ACTION" = "update" ]; then
    say "Getting the latest KeePassium source from the official repository"
    # Undo this script's local changes first (they are re-applied by the next build).
    git checkout -- .
    git fetch https://github.com/keepassium/KeePassium.git master
    git -c user.name="Personal build" -c user.email="personal-build@localhost" \
        merge --no-edit FETCH_HEAD
    say "Up to date. Now run:  scripts/personal-build.sh mac   (or ios)"
    exit 0
fi

# --- 1. Check the tools ------------------------------------------------------
say "Checking Xcode"
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
case "$DEV_DIR" in
    *Xcode*.app*) ;;
    *) fail "Full Xcode is not selected (currently: '${DEV_DIR:-none}').
Install Xcode from the App Store, open it once, then run:
    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" ;;
esac
xcodebuild -version | head -1
XCODE_MAJOR="$(xcodebuild -version | head -1 | sed -E 's/Xcode ([0-9]+).*/\1/')"
if [ "$XCODE_MAJOR" -lt 26 ]; then
    fail "This version of KeePassium needs Xcode 26 or newer. Update Xcode in the App Store."
fi

# --- 2. Find your signing team --------------------------------------------------
say "Looking for your Apple Development certificate"
if [ -z "${TEAM_ID:-}" ]; then
    CERT_DIR="$(mktemp -d)"
    security find-certificate -a -c "Apple Development" -p > "$CERT_DIR/all.pem" 2>/dev/null || true
    awk -v d="$CERT_DIR" '/BEGIN CERTIFICATE/{n++} n{print > (d "/c" n ".pem")}' "$CERT_DIR/all.pem"
    TEAMS="$(for c in "$CERT_DIR"/c*.pem; do
            [ -f "$c" ] || continue
            openssl x509 -in "$c" -noout -subject 2>/dev/null \
                | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p'
        done | sort -u)"
    rm -rf "$CERT_DIR"
    COUNT="$(printf '%s' "$TEAMS" | grep -c . || true)"
    if [ "$COUNT" -eq 0 ]; then
        fail "No 'Apple Development' certificate found.
In Xcode: Settings > Apple Accounts > select your account > select your team
> Manage Certificates > '+' > Apple Development. Then run this script again."
    elif [ "$COUNT" -gt 1 ]; then
        echo "Several teams found:"; echo "$TEAMS"
        fail "Run again with one of them, e.g.:  TEAM_ID=$(echo "$TEAMS" | head -1) $0 $ACTION"
    fi
    TEAM_ID="$TEAMS"
fi
TEAM_LC="$(echo "$TEAM_ID" | tr '[:upper:]' '[:lower:]')"
PREFIX="personal.${TEAM_LC}.keepassium"
APP_GROUP="group.${PREFIX}"
echo "Team ID:    $TEAM_ID"
echo "App ID:     ${PREFIX}.pro"
echo "App group:  ${APP_GROUP}"

# --- 3. Personalize the project ---------------------------------------------------
say "Pointing the project at your Apple ID"
PBX_APP="KeePassium.xcodeproj/project.pbxproj"
PBX_LIB="KeePassiumLib/KeePassiumLib.xcodeproj/project.pbxproj"
APPGROUP_SWIFT="KeePassiumLib/KeePassiumLib/util/AppGroup.swift"
ENTITLEMENTS=(
    "KeePassium/KeePassium.entitlements"
    "KeePassium/KeePassium-macOS.entitlements"
    "KeePassium AutoFill/KeePassium_AutoFill.entitlements"
    "KeePassium AutoFill/KeePassium_AutoFill-macOS.entitlements"
)
for f in "$PBX_APP" "$PBX_LIB" "$APPGROUP_SWIFT" "${ENTITLEMENTS[@]}"; do
    [ -f "$f" ] || fail "Missing file: $f (is this the KeePassium folder?)"
done

# Signing team (any team ID that is still the official one, or a previous run's).
perl -pi -e "s/DEVELOPMENT_TEAM = [A-Z0-9]+;/DEVELOPMENT_TEAM = ${TEAM_ID};/g" "$PBX_APP" "$PBX_LIB"

# Bundle IDs of the Pro app, its extensions and the Mac helper bundle.
perl -pi -e "s/com\.keepassium\.ios\.pro(?=[.;\"])/${PREFIX}.pro/g; s/com\.keepassium\.MacUtils;/${PREFIX}.MacUtils;/g" "$PBX_APP"

# App group: in code and in the entitlements.
perl -pi -e "s/\"group\.com\.keepassium\"/\"${APP_GROUP}\"/" "$APPGROUP_SWIFT"
REMOVE_KEYS=(
    com.apple.developer.associated-domains
    com.apple.developer.icloud-container-identifiers
    com.apple.developer.icloud-services
    com.apple.developer.ubiquity-container-identifiers
    com.apple.developer.ubiquity-kvstore-identifier
)
if [ "$PAID" -eq 0 ]; then
    REMOVE_KEYS+=(com.apple.developer.authentication-services.autofill-credential-provider)
fi
for f in "${ENTITLEMENTS[@]}"; do
    perl -pi -e "s#<string>group\.com\.keepassium</string>#<string>${APP_GROUP}</string>#" "$f"
    for key in "${REMOVE_KEYS[@]}"; do
        /usr/libexec/PlistBuddy -c "Delete :${key}" "$f" >/dev/null 2>&1 || true
    done
done
echo "Done. (To undo all of this later: git checkout -- .)"

if [ "$ACTION" = "prepare" ]; then
    say "Prepared. Open KeePassium.xcworkspace in Xcode, pick the 'KeePassium Pro' scheme and press Run."
    exit 0
fi

# --- 4. Build ------------------------------------------------------------------------
COMMON=(
    -workspace KeePassium.xcworkspace
    -scheme "KeePassium Pro"
    -configuration Release
    -derivedDataPath "$ROOT/build"
    -allowProvisioningUpdates
    -allowProvisioningDeviceRegistration
    -skipMacroValidation
    -skipPackagePluginValidation
)

case "$ACTION" in
mac)
    say "Building the Mac app (first build takes 5-15 minutes)"
    # By default only for this Mac's own chip (faster); --universal adds Intel too.
    echo "Architectures: $MAC_ARCHS"
    xcodebuild build "${COMMON[@]}" \
        -destination 'generic/platform=macOS,variant=Mac Catalyst' \
        ARCHS="$MAC_ARCHS" \
        > "$ROOT/build-mac.log" 2>&1 || {
            grep -E "error:" "$ROOT/build-mac.log" | head -20
            fail "Build failed. Full log: $ROOT/build-mac.log"
        }
    APP="$(find "$ROOT/build/Build/Products/Release-maccatalyst" -maxdepth 1 -name "*.app" | head -1)"
    [ -n "$APP" ] || fail "Build finished but no .app was found."
    mkdir -p "$HOME/Applications"
    DEST="$HOME/Applications/$(basename "$APP")"
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    say "Installed: $DEST"
    open -R "$DEST"
    ;;
ios)
    say "Looking for a connected iPhone/iPad"
    DEVICES_JSON="$(mktemp)"
    xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null 2>&1 || true
    read -r DEVICE_ID DEVICE_UDID <<<"$(python3 -c '
import json,sys
d=json.load(open(sys.argv[1])).get("result",{}).get("devices",[])
d=[x for x in d if x.get("hardwareProperties",{}).get("platform")=="iOS"]
print(d[0]["identifier"], d[0]["hardwareProperties"].get("udid","") if d else "")' "$DEVICES_JSON" 2>/dev/null || true)"
    rm -f "$DEVICES_JSON"
    [ -n "$DEVICE_ID" ] || fail "No iPhone/iPad found. Connect it with a cable, unlock it, tap 'Trust', and turn on Developer Mode (Settings > Privacy & Security)."
    say "Building for iPhone/iPad (first build takes 5-15 minutes)"
    if [ -n "${DEVICE_UDID:-}" ]; then DEST_SPEC="id=$DEVICE_UDID"; else DEST_SPEC="generic/platform=iOS"; fi
    xcodebuild build "${COMMON[@]}" \
        -destination "$DEST_SPEC" \
        > "$ROOT/build-ios.log" 2>&1 || {
            grep -E "error:" "$ROOT/build-ios.log" | head -20
            fail "Build failed. Full log: $ROOT/build-ios.log"
        }
    APP="$(find "$ROOT/build/Build/Products/Release-iphoneos" -maxdepth 1 -name "*.app" | head -1)"
    [ -n "$APP" ] || fail "Build finished but no .app was found."
    say "Installing on the device"
    xcrun devicectl device install app --device "$DEVICE_ID" "$APP"
    say "Installed. On the device, trust your Apple ID once: Settings > General > VPN & Device Management."
    ;;
*)
    fail "Unknown action '$ACTION'. Use: mac, ios, prepare or update."
    ;;
esac
