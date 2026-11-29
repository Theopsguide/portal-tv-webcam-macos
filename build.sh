#!/bin/bash
set -euo pipefail
umask 077
if [[ "$#" != 2 ]]; then
    printf 'Usage: %s "/path/to/Portal Webcam.app" "/path/to/private-signing-directory"\n' "$0" >&2
    exit 64
fi
root="$(cd "$(dirname "$0")" && pwd -P)"
output="$1"
keys="$2"
[[ "$output" == /* && "$keys" == /* && "$output" == *.app ]] || {
    printf 'Use absolute paths for the application bundle and the signing directory.\n' >&2
    exit 64
}
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
sdk="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${PORTAL_ANDROID_BUILD_TOOLS:-36.0.0}"
android="$sdk/platforms/${PORTAL_ANDROID_PLATFORM:-android-37.0}/android.jar"
scratch="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/portal-webcam-build.XXXXXXXX")"
trap '/bin/rm -rf -- "$scratch"' EXIT
/bin/mkdir -p "$scratch/classes" "$scratch/dex"
contents="$output/Contents"
/bin/mkdir -p "$contents/Resources" "$contents/MacOS"
if [[ -n "${PORTAL_PREBUILT_COMPANION:-}" ]]; then
    checksum="$(/usr/bin/shasum -a 256 "$PORTAL_PREBUILT_COMPANION" | /usr/bin/cut -d' ' -f1)"
    [[ "$checksum" == 203f99fac587572b8256801eb39d27b56c7ffa21e654d8c8710dec4f95f916ad ]] || {
        printf 'The prebuilt companion must match the v0.4 signed release.\n' >&2
        exit 1
    }
    /bin/cp "$PORTAL_PREBUILT_COMPANION" "$contents/Resources/PortalCam.apk"
else
    [[ -x "$JAVA_HOME/bin/javac" && -x "$tools/aapt2" && -f "$android" ]] || {
        printf 'Install a JDK and matching Android SDK tools. See the build guide for defaults and overrides.\n' >&2
        exit 1
    }
    if [[ ! -d "$keys" ]]; then
        /bin/mkdir -m 700 -p "$keys"
    fi
    if [[ ! -e "$keys/portal-signing.p12" ]]; then
        [[ -s "$keys/password" ]] || /usr/bin/openssl rand -hex 32 > "$keys/password"
        "$JAVA_HOME/bin/keytool" -genkeypair -storetype PKCS12 -keystore "$keys/portal-signing.p12" \
            -storepass:file "$keys/password" -alias portal-webcam -keyalg RSA -keysize 3072 \
            -validity 10000 -dname 'CN=Portal Webcam Local Build'
    fi
    [[ -s "$keys/password" ]] || { printf 'Signing password file is missing.\n' >&2; exit 1; }
    "$JAVA_HOME/bin/javac" --release 8 -Xlint:-options -cp "$android" -d "$scratch/classes" \
        "$root"/android/java/com/portalcam/{CameraService,CameraSettings,MainActivity,MjpegServer}.java
    find "$scratch/classes" -name '*.class' -print | sort > "$scratch/class-list"
    classes=()
    while IFS= read -r class; do classes+=("$class"); done < "$scratch/class-list"
    "$tools/d8" --release --min-api 28 --lib "$android" --output "$scratch/dex" "${classes[@]}"
    "$tools/aapt2" link -o "$scratch/package.apk" --manifest "$root/android/AndroidManifest.xml" \
        --min-sdk-version 28 --target-sdk-version 29 -A "$root/android/assets" -I "$android"
    (cd "$scratch/dex" && /usr/bin/zip -q "$scratch/package.apk" classes.dex)
    "$tools/zipalign" -f 4 "$scratch/package.apk" "$scratch/aligned.apk"
    "$tools/apksigner" sign --v4-signing-enabled false --ks "$keys/portal-signing.p12" \
        --ks-key-alias portal-webcam --ks-pass "file:$keys/password" \
        --out "$contents/Resources/PortalCam.apk" "$scratch/aligned.apk"
    "$tools/apksigner" verify --min-sdk-version 28 --print-certs "$contents/Resources/PortalCam.apk"
fi
/bin/cp "$root"/launcher/{PortalSession,FindAdb.sh,Scene.json,OBS-Profile.ini,Feed.html,TestPattern.html,StartVirtualCamera.lua} "$contents/Resources/"
/bin/cp "$root/launcher/Info.plist" "$contents/Info.plist"
/bin/cp "$root/LICENSE" "$root/THIRD-PARTY-LICENSES.txt" "$contents/Resources/"
chmod 755 "$contents/Resources/PortalSession"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -module-cache-path "$scratch/swift-cache" -O \
    -o "$contents/MacOS/Portal Webcam" "$root"/launcher/{Launcher,CameraControls,USBStartPolicy}.swift
/usr/bin/codesign --force --sign - "$output"
/usr/bin/codesign --verify --deep --strict "$output"
