# Native macOS preview and camera extension

The unsigned development app shows live USB video inside its own preview window. It uses the same Android companion as the OBS launcher and works independently of OBS. Follow the [build guide](build.md) and close any existing Portal session before starting the preview.

A signed build uses a Core Media I/O system extension to register a system-wide device named **Portal Camera**. The publisher checks the producing app's signing identity. The extension is a development path and still needs a signed end-to-end test.

## Signing and release plan

1. Pick an Apple Developer team and an authorized Developer ID Application identity. Configure `PORTAL_SIGNING_TEAM` and `PORTAL_SIGNING_IDENTITY`. Choose a unique bundle identifier with `PORTAL_BUNDLE_ID` if needed.
2. Supply matching provisioning profiles via `PORTAL_HOST_PROFILE` and `PORTAL_EXTENSION_PROFILE` when required by the signing configuration. Build the app using [the native build command](build.md#build-the-native-usb-preview), notarize it, and staple the ticket.
3. On a clean Mac, put the signed app in Applications. Use **Add Portal Camera** and approve the extension in System Settings.
4. Verify camera selection and continuous video in Photo Booth and the meeting apps. Check that a different producer is rejected. Test macOS login, USB disconnect and reconnect, and a full cold Portal boot without HDMI.
5. Publish signed binaries after these tests pass. Keep developer certificates, provisioning credentials, and Android signing keys out of the repository.

See Apple's [camera extension guide](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o) for activation requirements.
