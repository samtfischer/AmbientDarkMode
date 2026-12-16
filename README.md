# Ambient Dark Mode

`Ambient Dark Mode` is a macOS menu bar app that watches ambient-light conditions and switches macOS between Light and Dark appearance using configurable thresholds.

## How it works

- It reads the Studio Display ambient-light sensor directly over its HID sensor service and uses the illuminance field reported by that device.
- It still supports older LMU-style ambient-light sensors on Macs that expose `AppleLMUController`.
- If a compatible direct sensor is not available, it falls back to using the display's live brightness level as a proxy for ambient light.
- It uses a hysteresis window plus a dwell timer to avoid flickering between Light and Dark mode.

## Build and run

```bash
swift build
swift run
```

To build the `.app` bundle inside `dist/` (without installing into `/Applications`):

```bash
./scripts/package_app.sh
```

You can also open [Package.swift](/Users/samfischer/AmbientDarkMode/Package.swift) in Xcode and run the package there.

## Permissions

- On first appearance change, macOS may ask you to allow Automation access to `System Events`. The app uses that permission to toggle system Light/Dark mode.
- If the direct sensor path is unavailable on a given display or macOS version, keeping the display's automatic brightness behavior enabled will give the proxy fallback the best results.

## Tuning

- `Switch to Dark At`: the normalized light level below which the app starts counting down toward Dark Mode.
- `Switch to Light At`: the normalized light level above which the app starts counting down toward Light Mode.
- `Dwell Time`: how long the threshold crossing must persist before appearance changes.
- `Poll Interval`: how often the app samples the current light signal.

## iOS Dark Mode Sync (Email Trigger)

Expand **iOS Dark Mode Sync (Email)** in the app window to send a trigger email whenever macOS switches between Light and Dark mode:

- **Direct SMTP (iCloud):** Sends silently in the background via `smtp.mail.me.com:587` using an iCloud [app-specific password](https://account.apple.com) stored in your macOS Keychain.
- **Apple Mail (Mail.app):** Sends using your existing Mail.app account (no extra password required).
- **Subjects sent:** `[AmbientDarkMode] Dark` and `[AmbientDarkMode] Light` (customizable prefix).

### iPhone Setup (Shortcuts)
1. Open **Shortcuts** → **Automation** → **+** → **Email**.
2. Create one automation for **Subject Contains** `[AmbientDarkMode] Dark` → **Run Immediately** → **Set Appearance** to **Dark**.
3. Create a second automation for **Subject Contains** `[AmbientDarkMode] Light` → **Run Immediately** → **Set Appearance** to **Light**.

### Note on iCloud Mail Rules (Skip Inbox / Archive)
- In [iCloud.com/mail](https://www.icloud.com/mail) → **Settings** → **Rules**, you can add a rule for **Subject contains** `[AmbientDarkMode]` → **Move to Archive** (and optionally mark as read).
- **Important:** iOS Shortcuts Email automations rely on iOS Mail receiving push delivery/notification for the message. If a server-side iCloud Mail rule moves the email out of the Inbox *before* push notification fires, iOS may not trigger the automation. Test using the app's **Test Dark Email** / **Test Light Email** buttons first with the rule off, then with the rule enabled, to verify whether your iOS version still fires the Shortcut when archived on arrival.
