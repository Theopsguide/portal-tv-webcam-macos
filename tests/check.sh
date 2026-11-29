#!/bin/bash
set -euo pipefail

if [[ "$#" -gt 1 || ( "$#" -eq 1 && "${1:-}" != --offline ) ]]; then
    printf 'Usage: %s [--offline]\n' "$0" >&2
    exit 64
fi

root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$root"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/portal-webcam-check.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
target="$(uname -m)-apple-macos13.0"

for script in build.sh native/build.sh launcher/FindAdb.sh launcher/PortalSession native/launcher/PortalSession; do
    /bin/bash -n "$script"
done

source launcher/FindAdb.sh
mkdir -p "$scratch/bin" "$scratch/custom-sdk/platform-tools"
printf '#!/bin/sh\nexit 0\n' > "$scratch/bin/adb"
chmod +x "$scratch/bin/adb"
cp "$scratch/bin/adb" "$scratch/custom-sdk/platform-tools/adb"
[[ "$(PORTAL_ADB="$scratch/bin/adb" find_adb)" == "$scratch/bin/adb" ]]
[[ "$(PORTAL_ADB= ANDROID_SDK_ROOT="$scratch/custom-sdk" find_adb)" == "$scratch/custom-sdk/platform-tools/adb" ]]
if PORTAL_ADB=relative/adb find_adb >/dev/null; then
    printf 'ADB discovery accepted a relative override.\n' >&2
    exit 1
fi
printf 'PASS: shell syntax and ADB discovery.\n'

swift=(xcrun swiftc -swift-version 5 -target "$target" -module-cache-path "$scratch/swift-cache")
"${swift[@]}" -typecheck launcher/{Launcher,CameraControls,USBStartPolicy}.swift
"${swift[@]}" -typecheck native/camera/{NativeFormat,main}.swift
"${swift[@]}" -typecheck native/camera/NativeFormat.swift native/launcher/{Launcher,PortalSink}.swift launcher/CameraControls.swift
"${swift[@]}" -o "$scratch/usb-check" launcher/USBStartPolicy.swift tests/USBStartPolicyCheck.swift
"$scratch/usb-check"

if [[ -z "${JAVA_HOME:-}" ]]; then
    studio_jdk=/Applications/Android\ Studio.app/Contents/jbr/Contents/Home
    if [[ -x "$studio_jdk/bin/javac" ]]; then
        export JAVA_HOME="$studio_jdk"
    else
        export JAVA_HOME="$(/usr/libexec/java_home)"
    fi
fi
mkdir -p "$scratch/java"
"$JAVA_HOME/bin/javac" -d "$scratch/java" tests/ServerSmoke.java android/java/com/portalcam/{MjpegServer,CameraSettings}.java
if [[ "${1:-}" == --offline ]]; then
    printf 'PASS: HTTP smoke test compiles. Loopback execution skipped.\n'
else
    python3 tests/smoke-server.py "$scratch/java"
fi
