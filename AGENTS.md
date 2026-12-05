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

The Java in `phone/` is already built into `phone/phone.jar` and `phone/share.apk`. To change it you need JDK 21 and r8, then `phone/build.sh` or `phone/share/build.sh`.

## Where things are

- `src/main.swift`: launch, finding the phone, starting scrcpy, switching between USB and Wi-Fi
- `src/Setup.swift`: first-time setup. `Facts.step` decides which step shows.
- `src/Companion.swift`: follows the phone window; pausing, locking, controls around the window
- `src/Connection.swift`, `Bridge.swift`, `Warning.swift`: dropped connections and what's shown meanwhile
- `src/StatusItem.swift`, `MenuPanel.swift`, `NavBar.swift`: menu bar, right-click menu, navigation bar
- `src/Notifications.swift`, `AppIcons.swift`: the phone's notifications
- `src/Calls.swift`, `CallAudio.swift`, `SoundDevices.swift`, `phone/Call.java`: phone calls
- `src/Clipboard.swift`, `Drops.swift`, `Inbox.swift`, `phone/share/`: clipboard and files
- `src/*.m`: built into `scroll.dylib`, which is loaded into scrcpy to change its window, gestures and keyboard

The app and the library inside scrcpy talk through notifications named `local.myphone.<name>.<scrcpy pid>`.

## Things to know

- It builds with Apple's command line tools alone, not Xcode. SwiftUI's `@State` doesn't compile there, so use an `ObservableObject`, with one variable per `@Published`.
- adb can hang after the Mac sleeps. Use `lines` and `quiet`, which have time limits.
- Anything from the phone that goes into a shell command must be checked first, as `Notifications.swift` does with package names.
- `src/window.m` and freezing the last picture depend on scrcpy's internals. Check them after updating scrcpy; freezing is only on for 5.0.1.
- scrcpy and adb are expected in `/opt/homebrew/bin`.
- `signing.keychain-db` and `phone/share/share.keystore` are private and not in git. Never commit or share them. Without the first, macOS asks for permissions again; without the second, Send to Mac can't be updated, only reinstalled.
