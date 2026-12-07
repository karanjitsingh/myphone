# Working on My Phone

A Mac menu bar app that mirrors and controls an Android phone. It runs `scrcpy` for the phone window and `adb` for everything else. README.md covers what it does and how people set it up.

## Build

| Command | What it does |
|---|---|
| `./build.sh` | Builds `build/My Phone.app` |
| `./build.sh install` | Also replaces the copy in /Applications and opens it. This closes an open phone window and ends a call's sound on the Mac. |
| `./build.sh install --background` | The same, without opening the phone window |
| `./build.sh share` | Makes `build/My Phone.zip` to send to someone |

There are no automated tests. `"build/My Phone.app/Contents/MacOS/MyPhone" --test-sound` checks call sound; it uses the microphone for a second and plays nothing.

Logs: `log stream --predicate 'subsystem == "local.myphone"'`. Never log notification text, clipboard contents or file names.

### The phone side

The Java in `phone/` is already built into `phone/phone.jar` (from `phone/helper/`) and `phone/share.apk` (from `phone/app/`). Rebuilding needs JDK 21 and r8, kept in the git-ignored `build-tools/`:

```
JAVA_HOME=$(echo $PWD/build-tools/jdk/*/Contents/Home) R8=$PWD/build-tools/r8.jar phone/helper/build.sh
JAVA_HOME=$(echo $PWD/build-tools/jdk/*/Contents/Home) R8=$PWD/build-tools/r8.jar phone/app/build.sh
```

After changing `phone/helper/Agent.java`, raise `PhoneLink.version`; after changing the app, raise its `versionCode` in `phone/app/package.py` and `PhoneLink.appVersion`. My Phone then updates phones by itself, over the link if need be.

## How it reaches the phone

Wireless debugging stays off. `phone/helper/Agent.java` is a small helper, started over adb (the cable, the first time) and running as the shell user until the phone restarts. It listens on Wi-Fi, accepts only this Mac's certificate over TLS, and speaks adb's own protocol inside. `mac/Connection/PhoneLink.swift` gives the Mac's adb a local address, `127.0.0.1:47101`, and passes each connection to the phone, so the rest of the app sees an ordinary adb device.

- Keys: the Mac's and the phone's are made on first use, kept in `~/Library/Application Support/local.myphone/link`, never in the keychain.
- Speed: the Mac's adb runs with `ADB_BURST_MODE=1`, and the helper supports adb's delayed acks. Without both, every packet waits a Wi-Fi round trip.
- Dead connections: TCP keepalive and `TCP_USER_TIMEOUT` end them within minutes, which also stops anything they started, such as scrcpy's sound capture. While the My Phone app is open, it asks the helper for status every few seconds, and the helper checks its connections then: at once if the phone has left the network, else with keepalive probes every 2 seconds.
- After the phone restarts, the helper is gone. The My Phone app (`phone/app/src/Restart.java`) turns wireless debugging on for a few minutes, only on Wi-Fi networks the Mac has used; the Mac reconnects, starts the helper and turns it off again.
- The helper needs USB debugging on: with it off, adbd runs only for wireless debugging, and turning that off ends the helper. So neither side turns wireless debugging off then; the Mac turns USB debugging back on instead (restarting adbd, after which it starts the helper again).
- The My Phone app reaches the helper on `127.0.0.1` with a secret left in its own folder (apps may not connect to the shell's Unix sockets).

## Where things are

```
mac/            the Mac app (Swift), one folder per area; Info.plist
phone/helper/   the helper on the phone and the small programs it runs (Java), built into phone/phone.jar
phone/app/      the My Phone app on the phone, built into phone/share.apk
tools/          icon.swift (draws the app icon), sign.sh
docs/           the README's pictures
```

- `mac/App/`: `main.swift` (launch, sleep and wake), `Shell.swift` (running adb and other tools: `lines`, `quiet`, `makeProcess`; the log, scrcpy's log file), `StatusItem.swift` and `MenuPanel.swift` (menu bar menu and right-click menu), `Setup.swift` (first-time setup; `Facts.step` decides which step shows)
- `mac/Window/`: `Mirror.swift` (starting the phone window's scrcpy, from a copy inside `~/Library/Caches/local.myphone/My Phone.app` so it has the right name and icon; opening, bringing forward, moving to another connection; `Launches`), `Companion.swift` (follows the phone window; pausing, locking, the right-click menu), `Bridge.swift` and `Warning.swift` (what's shown while the connection changes or fails), `NavBar.swift`, `Trackpad.swift`
- Paused (the phone used directly): `Companion.cutStream` ends the window's scrcpy server on the phone to save battery; `scroll.m` keeps the window up (it swallows scrcpy's disconnect events, and ignores SIGPIPE so writes to the dead connection can't end it) under a solid "Paused" screen. A click runs `resumeStream` (Mirror.swift), which starts a new window in its place, as for a connection change. The sound's server (`video=false`) is left alone.
- `mac/Connection/`: `Connection.swift` (finding the phone with `findPhone`, whether it answers with `Reach`, watching for a dropped or better connection), `PhoneLink.swift` (the encrypted link; the helper is `phone/helper/Agent.java`)
- `mac/Sound/`: `MacSound.swift`, the phone's sound on the Mac, a separate scrcpy with no video or window (the phone window runs with `--no-audio`), started and stopped as the phone is used on the Mac, paused, or moved by hand. The phone app moves it through the helper, which logs to the `MyPhoneSound` tag that the Mac's notification stream follows. Two scrcpy at once need their own ports (window 27183-27191, sound 27192-27199) and launches at least 3 seconds apart: scrcpy deletes its server file from the phone just after starting, so one starting at that moment fails (`Launches`). Also phone calls: `Calls.swift`, `CallAudio.swift`, `SoundDevices.swift`, with `phone/helper/Call.java`.
- `mac/Sharing/`: `Clipboard.swift`, `Drops.swift`, `Inbox.swift`: clipboard and files
- `mac/Notifications/`: `Notifications.swift`, `AppIcons.swift`: the phone's notifications
- `mac/InScrcpy/`: built into `scroll.dylib`, which is loaded into scrcpy. `window.m` draws the window buttons, the navigation bar and the overlay (asleep, passcode, paused) inside the phone window, and keeps the window the phone's shape; `scroll.m` handles gestures and keys; `keyboard.m` unplugs scrcpy's keyboard while the phone is used directly.
- `phone/app/`: status, sound and call switches, Received files, Reset, Reconnect, Send to Mac, restart recovery (`src/Restart.java`)

The app and the library inside scrcpy talk through notifications named `local.myphone.<name>.<scrcpy pid>`, and a distributed notification for the overlay's text.

## Things to know

- It builds with Apple's command line tools alone, not Xcode. SwiftUI's `@State` doesn't compile there, so use an `ObservableObject`, with one variable per `@Published`.
- adb can hang after the Mac sleeps. Use `lines` and `quiet`, which have time limits.
- Anything from the phone that goes into a shell command must be checked first, as `Notifications.swift` does with package names.
- `mac/InScrcpy/window.m` and freezing the last picture depend on scrcpy's internals. Check them after updating scrcpy; freezing is only on for 5.0.1.
- scrcpy and adb are expected in `/opt/homebrew/bin`.
- `signing.keychain-db` and `phone/app/share.keystore` are private and not in git. Never commit or share them. Without the first, macOS asks for permissions again; without the second, the phone app can't be updated, only reinstalled.
