# Setup and troubleshooting

## Requirements

- A Facebook or Meta Portal TV camera bar, its power adapter, and a USB-C cable that carries data.
- A Mac running macOS 13 or later. See [what was tested](compatibility.md).
- [OBS Studio for macOS](https://obsproject.com/download) in `/Applications` or `~/Applications`.
- [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) for `adb`. The launcher checks the Android SDK locations set by `ANDROID_SDK_ROOT` and `ANDROID_HOME`, the standard Android Studio SDK under `~/Library/Android/sdk`, `/opt/homebrew/bin`, `/usr/local/bin`, and then its inherited `PATH`. When launching the helper with an environment, `PORTAL_ADB` can point to the absolute path of an executable `adb`.

## First connection

1. Complete Portal setup on a display and enable **Settings → Debug → ADB Enabled**. If the Portal is already configured, HDMI can stay unplugged during capture.
2. Keep the Portal on its own power adapter and connect USB-C directly to the Mac. Unlock the Mac and accept its USB accessory prompt if one appears. On the Portal, approve the Mac’s USB debugging key if prompted.
3. Open OBS Studio and approve **OBS Media Extension** if macOS asks. On recent macOS releases, check **System Settings → General → Login Items & Extensions**. Quit OBS when setup is complete.
4. Open **Portal Webcam**. Click **Start** and wait for **Portal video is live**. Select **OBS Virtual Camera** in the meeting app and choose a Mac or external microphone separately.

## Common issues

| Symptom | Action |
| --- | --- |
| Mac cannot see the Portal | Check the Portal’s separate power supply. Use a known USB-C data cable directly to an unlocked Mac and approve the accessory if prompted. |
| USB debugging authorization fails | Reconnect with the Portal settings on a display and approve the debugging prompt. Disconnect other USB Android devices during setup. |
| Portal is visible but no frames arrive | Open its physical lens cover and make sure the red privacy light is off. Give the Portal time to finish booting, then click **Start**. |
| OBS is already open | Save your OBS work and quit OBS before starting Portal Webcam. The launcher starts a dedicated OBS scene. |
| OBS has a recovery dialog | Open OBS, finish its recovery prompt, then quit it normally. Start Portal Webcam again so OBS can run the webcam scene and its start script. |
| App reports a different paired Portal | The launcher pairs to the first successful Portal. Stop the launcher before resetting the pairing. Remove the local `portal-serial` pairing file in `~/Library/Application Support/Portal Webcam`, then reconnect the device you mean to pair. |
| A self-built APK is rejected | Android requires the same signing key to update an installed companion. Rebuild with the original local key, or remove the old `com.portalcam.secure` companion from your Portal before installing a differently signed build. |

## Stop

Use **Stop Camera** or **Quit Portal Webcam** from the menu bar. Closing the control window leaves the current session running. Unplugging USB ends the data connection. The Portal companion also stops capture if its preview closes or the Mac stops requesting frames.
