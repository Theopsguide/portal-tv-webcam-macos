# Portal TV Webcam for macOS

Use the Facebook or Meta Portal TV camera bar as a 720p USB webcam on a Mac. Portal Webcam starts OBS in the background and makes the feed available as **OBS Virtual Camera**. Once setup is complete, the Portal can run with HDMI unplugged.

**Experimental release.** The OBS launcher has been tested on one Apple Silicon Mac with a physical Portal TV. The native macOS camera has a working local USB preview and an experimental system extension.

## Quick start

1. [Build Portal Webcam](docs/build.md) or use the experimental release package. Install [OBS Studio](https://obsproject.com/download) in Applications and [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools). Install the Platform-Tools through Android Studio or place `adb` in one of the locations in the [setup guide](docs/setup.md).
2. Power the Portal from its adapter. If you need to set it up or enable **Settings → Debug → ADB Enabled**, connect it to a display over HDMI. Open the camera shutter and make sure the red privacy light is off.
3. Connect a USB-C **data cable** from the Portal to the Mac. Allow the accessory on your Mac and approve USB debugging on the Portal if prompted. Open OBS once to approve its macOS media extension, then quit OBS.
4. Open **Portal Webcam** and click **Start**. Select **OBS Virtual Camera** for video and a Mac or external microphone for audio in your meeting app.

The menu bar has **Start Camera**, **Stop Camera**, and **Camera Settings**. The settings panel has digital zoom, brightness, contrast, mirroring, and hardware exposure on the tested Portal. Enable **Start on USB connection** and optionally **Open at login** for automatic startup. With USB auto-start enabled, connecting the Portal can activate its camera before a meeting app opens.

[Setup and troubleshooting](docs/setup.md) · [Build and verify](docs/build.md) · [Compatibility and test coverage](docs/compatibility.md)

## How it works

```mermaid
flowchart LR
    A["Portal TV camera"] --> B["Authenticated USB tunnel"]
    B --> C["Mac launcher and OBS"]
    C --> D["Meeting app"]
```

The launcher uses authorized USB debugging to start an Android companion on the Portal. The companion serves frames on loopback with a session token. ADB forwards the connection over USB to a Mac loopback port. The launcher checks that the port is local and the feed requires authentication. The Portal’s hardware privacy controls still apply.

## Native macOS development

The app under [native/](native/) can preview USB video without OBS. macOS requires an Apple-signed camera extension and user approval to show **Portal Camera** in system camera pickers. See the [native development and release plan](docs/native.md).

## Credits

The Android companion builds on [PortalCam by Dragon Creator](https://github.com/moonubhunter/portal-tv-webcam/tree/7f2395480a57af50bad1cc32944bbe968527ab59). See the [upstream MIT notice](THIRD-PARTY-LICENSES.txt). New project code is under the [MIT License](LICENSE). This is an independent project for Meta Portal TV owners.
