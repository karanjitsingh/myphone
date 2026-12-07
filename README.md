# My Phone

Your Android phone, in a window on your Mac. Use its apps, hear its sound, answer its calls and get its notifications, all without picking it up.

![The phone on the Mac, with the menu bar menu and the right-click menu](docs/phone.png)

- Mirror and control the phone over Wi-Fi or USB, with sound
- Get its notifications on the Mac, even with the phone window closed
- Copy and paste text and images, and drop files onto the phone
- Send photos, files and links from the phone's Share menu to the Mac
- Answer phone calls on the Mac (experimental)
- Works on any Wi-Fi the Mac and phone share, over its own encrypted link: the phone never asks you to trust a network

## What you need

- A Mac with Apple silicon (M1 or newer) and macOS 14 or newer
- A phone with Android 11 or newer
- A USB cable, for the first-time setup

It was built and tested with one Samsung phone, on macOS 26 and 27. Other phones and macOS versions should work, but some features may not. Calls are the least certain, and need Android 13 or newer.

## Install

1. Unzip it and drag **My Phone** into your **Applications** folder.

2. Open the **Terminal** app, paste this line and press Return:

   ```
   xattr -dr com.apple.quarantine "/Applications/My Phone.app"
   ```

   My Phone isn't from a registered Apple developer, so macOS blocks it. This line tells your Mac to allow this one app. Only do it if you trust whoever sent it to you.

3. Open **My Phone**. A setup window opens and takes you through the rest.

## First-time setup

You need a USB cable for this part. The setup window shows one step at a time, checks it, and moves on by itself:

![Three of the setup steps](docs/setup.png)

1. **Plug in your phone.** If the Mac asks to allow the accessory, click **Allow**.
2. **Turn on developer options.** In the phone's Settings, open **About phone** (on Samsung, then **Software information**) and tap **Build number** 7 times.
3. **Turn on USB debugging** in **Developer options**. Leave it on afterwards: My Phone needs it, even with no cable plugged in.
4. **Install the phone tools.** The app gives you a line to paste into Terminal.
5. **Allow this Mac** when the phone asks. Tick **Always allow from this computer**.
6. **Add My Phone to your phone.** This puts **Send to Mac** in the phone's Share menu, lets the Mac reconnect after the phone restarts, and gives you a **Reset** button.
7. **Go wireless**, so you can unplug the cable. Or keep using the cable.

macOS may also ask about notifications and finding devices on your network. Allow both. It asks for the microphone only if you turn on calls.

## Using it

My Phone lives in the menu bar, under the phone icon. Closing the phone window keeps notifications coming.

| To do this | Do this |
|---|---|
| Back, Home, recent apps | Use the bar under the phone, or press **Esc** for Back |
| Move the phone | Drag the bar under it, or the window buttons above it |
| Volume, lock, phone screen off, landscape | Right-click the phone |
| Choose where sound plays | **Sound on Mac** in the right-click menu or the menu bar, or **Sound plays on** in the phone's My Phone app. By itself, sound plays on the Mac while you use the phone there, and goes back to the phone when you pick it up |
| Move a call between the Mac and the phone | The call pop-up, **Call on Mac** in the menu bar, or the phone's My Phone app |
| Snap it to a side of the screen | Like any window; it keeps the phone's shape |
| Send a file to the phone | Drop it on the phone; it goes to **From Mac** in the phone's storage |
| Send something to the Mac | Share > **Send to Mac** on the phone |
| Find what the phone sent | **Received files** in the menu bar (the **My Phone** folder in your home folder) |
| Answer calls on the Mac | Turn on **Calls on this Mac** in the menu bar |
| Only connect while the window is open | Turn off **Keep connected** in the menu bar |

When you pick up the phone and use it directly, the window pauses and the phone keeps its own keyboard.

**On the phone,** the **My Phone** app shows whether it's connected to your Mac, moves the sound, and opens **Received files** (the **From Mac** folder).

## If something's wrong

- **The phone has no sound:** its sound may be playing on the Mac. Choose **Phone** under **Sound plays on** in the My Phone app on the phone. If that doesn't help, tap **Reset**.
- **Can't find your phone after it restarted:** open the My Phone app on the phone and tap **Reconnect**. That works on a Wi-Fi network you've used with your Mac; otherwise plug the phone in once.
- **Can't find your phone otherwise:** check both are on the same Wi-Fi, and that **USB debugging** is still on. Some public Wi-Fi blocks devices from reaching each other; use the cable there.
- **Can't turn on USB debugging (Samsung):** turn off **Auto Blocker** in **Settings > Security and privacy**.
- **The Mac doesn't see the cable:** unlock the phone, and click **Allow** if the Mac asks about the accessory. Some cables only charge.
- **Changing phones:** close the phone window, then choose **Set up a phone** in the menu bar.

## Safety

The Mac can do a lot with your phone: see the screen, tap, read notifications, copy files and install apps. Only set it up with a Mac you own.

- Over Wi-Fi, the phone and Mac talk over an encrypted link. Each checks the other's key, and the phone accepts no other computer.
- Wireless debugging stays off, so Android's own debugging isn't open on any network. The My Phone app turns it on for a few minutes after the phone restarts, only on a Wi-Fi network your Mac has used, so the Mac can reconnect.
- USB debugging stays on. If it gets turned off while wireless debugging is on, My Phone turns it back on. Someone with your unlocked phone and a cable could ask it to trust their computer; the phone asks you first.
- To remove a Mac: in **Developer options**, choose **Revoke USB debugging authorizations**, then restart the phone and uninstall the My Phone app.
- My Phone has no account or server. It talks to the phone directly.

## Build it yourself

With [Homebrew](https://brew.sh) installed:

```
./build.sh install
```

It installs anything else it needs, then puts My Phone in Applications and opens it. `./build.sh share` makes a zip to send to someone.

The parts that run on the phone are already built, in `phone/`. Changing them needs a JDK and r8; see [AGENTS.md](AGENTS.md), which explains how the code works, for coding agents and people.

My Phone uses [scrcpy](https://github.com/Genymobile/scrcpy) to show and control the phone.

## License

[MIT](LICENSE). The "disconnected" icon in the built app comes from scrcpy, which uses the [Apache License 2.0](https://github.com/Genymobile/scrcpy/blob/master/LICENSE).
