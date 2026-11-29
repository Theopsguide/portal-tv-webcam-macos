#!/bin/bash
set -euo pipefail
umask 077

if [[ "$#" != 2 || "$1" != /*.app || -e "$1" || ! -f "$2" ]]; then
    printf 'Usage: %s /absolute/path/to/new/Portal-Camera.app /path/to/PortalCam.apk\n' "$0" >&2
    exit 64
fi
root="$(cd -- "$(dirname -- "$0")" && pwd -P)"
project="$(dirname -- "$root")"
staged="$(mktemp -d "${TMPDIR:-/tmp}/portal-native.XXXXXXXX")"
trap 'rm -rf -- "$staged"' EXIT

team="${PORTAL_SIGNING_TEAM:-}"
identity="${PORTAL_SIGNING_IDENTITY:--}"
if [[ "$identity" != - ]]; then
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { printf 'Set the Apple Developer team ID.\n' >&2; exit 64; }
    /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -F "$identity" >/dev/null || {
        printf 'The requested signing identity is unavailable in the Mac keychain.\n' >&2; exit 1;
    }
else
    team=UNSIGNED
fi

host_id="${PORTAL_BUNDLE_ID:-io.github.theopsguide.portalwebcam}"
[[ "$host_id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || {
    printf 'Set a valid reverse-DNS bundle identifier.\n' >&2; exit 64;
}
extension_id="$host_id.camera"
app="$staged/Portal Camera.app"
app_contents="$app/Contents"
ext="$app_contents/Library/SystemExtensions/$extension_id.systemextension"
ext_contents="$ext/Contents"
mkdir -p "$app_contents/MacOS" "$app_contents/Resources" "$ext_contents/MacOS"
python3 - "$app_contents" "$ext_contents" "$staged" "$team" "$host_id" "$extension_id" <<'PY'
import plistlib
import sys
from pathlib import Path

host, extension, staged = (Path(value) for value in sys.argv[1:4])
team, host_id, extension_id = sys.argv[4:]
common = {
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundleShortVersionString": "0.2",
    "CFBundleVersion": "2",
    "CFBundleSupportedPlatforms": ["MacOSX"],
    "LSMinimumSystemVersion": "13.0",
    "PortalSigningTeam": team,
    "PortalHostBundleID": host_id,
}

def write(destination, data):
    with destination.open("wb") as stream:
        plistlib.dump(data, stream)

write(host / "Info.plist", {**common,
    "CFBundleIdentifier": host_id, "CFBundlePackageType": "APPL",
    "CFBundleName": "Portal Camera", "CFBundleDisplayName": "Portal Camera",
    "CFBundleExecutable": "Portal Camera",
})
write(extension / "Info.plist", {**common,
    "CFBundleIdentifier": extension_id, "CFBundlePackageType": "SYSX",
    "CFBundleName": "Portal Camera Extension", "CFBundleDisplayName": "Portal Camera",
    "CFBundleExecutable": extension_id,
    "CMIOExtension": {"CMIOExtensionMachServiceName": f"{team}.{extension_id}"},
    "NSSystemExtensionUsageDescription": "Portal Camera makes video from your USB-connected Portal TV available to camera apps.",
})
group = f"{team}.{host_id}"
write(staged / "host-entitlements.plist", {
    "com.apple.developer.system-extension.install": True,
    "com.apple.security.application-groups": [group],
})
write(staged / "extension-entitlements.plist", {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.application-groups": [group],
})
PY

cp "$root/launcher/PortalSession" "$project/launcher/FindAdb.sh" "$project/LICENSE" \
    "$project/THIRD-PARTY-LICENSES.txt" "$app_contents/Resources/"
cp "$2" "$app_contents/Resources/PortalCam.apk"
chmod 755 "$app_contents/Resources/PortalSession"
architecture="$(uname -m)"
xcrun swiftc -swift-version 5 -target "$architecture-apple-macos13.0" -module-cache-path "$staged/swift-cache" -O \
    -o "$ext_contents/MacOS/$extension_id" "$root/camera/NativeFormat.swift" "$root/camera/main.swift"
xcrun swiftc -swift-version 5 -target "$architecture-apple-macos13.0" -module-cache-path "$staged/swift-cache" -O \
    -o "$app_contents/MacOS/Portal Camera" "$root/camera/NativeFormat.swift" \
    "$root"/launcher/{Launcher,PortalSink}.swift "$project/launcher/CameraControls.swift"

if [[ "$identity" == - ]]; then
    /usr/bin/codesign --force --sign - "$ext"
    /usr/bin/codesign --force --sign - "$app"
    printf 'Local compilation verified. This ad hoc build supports USB preview only.\n'
else
    if [[ -n "${PORTAL_HOST_PROFILE:-}" ]]; then
        cp "$PORTAL_HOST_PROFILE" "$app_contents/embedded.provisionprofile"
    fi
    if [[ -n "${PORTAL_EXTENSION_PROFILE:-}" ]]; then
        cp "$PORTAL_EXTENSION_PROFILE" "$ext_contents/embedded.provisionprofile"
    fi
    /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" \
        --entitlements "$staged/extension-entitlements.plist" "$ext"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" \
        --entitlements "$staged/host-entitlements.plist" "$app"
    printf 'Signed package built. Notarize it before installation.\n'
fi
/usr/bin/plutil -lint "$app_contents/Info.plist" "$ext_contents/Info.plist"
/usr/bin/codesign --verify --deep --strict "$app"
mv -- "$app" "$1"
