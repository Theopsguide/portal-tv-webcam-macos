# Build and verify

## Build the OBS launcher from source

Install the Apple Command Line Tools, a JDK, and the Android SDK. The verified local build used the Android Studio JDK, Android SDK platform `android-37.0`, and Android Build-Tools `36.0.0`. Set `JAVA_HOME`, `ANDROID_SDK_ROOT`, `PORTAL_ANDROID_PLATFORM`, or `PORTAL_ANDROID_BUILD_TOOLS` to use different installed tools. This repo has no Gradle dependencies.

Run from the repository root:

```sh
./build.sh "$PWD/Portal Webcam.app" "$PWD/private-signing"
```

Use the same private Android signing directory for later updates on your own Portal. Keep the keystore and its password private. The app bundle contains the signed Android companion and an ad hoc signed Mac launcher.

## Build the native USB preview

```sh
./native/build.sh "$PWD/Portal Camera Preview.app" "$PWD/Portal Webcam.app/Contents/Resources/PortalCam.apk"
```

Use the companion you built from this source or took from a trusted project release. Open the preview and select **Preview** after stopping any active session in the OBS launcher.

## Checks

With a JDK, Python 3, and Apple's compiler tools available:

```sh
./tests/check.sh
```

The checks validate shell syntax, type-check both Mac hosts and the camera extension, exercise USB auto-start, and test the Android companion's local HTTP API with a small in-memory test frame. Use `./tests/check.sh --offline` in environments that prohibit binding a loopback port.

For hardware verification, start the OBS launcher on a connected Portal and confirm the virtual camera in an app. Stop it cleanly. Start again with HDMI disconnected and test zoom, exposure, and reset. Use the native preview independently. See [compatibility](compatibility.md) for recorded coverage.
