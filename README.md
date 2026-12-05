# My Phone

See and use your Android phone on your Mac.

![The phone on the Mac, with the menu bar menu and the right-click menu](docs/phone.png)

- Mirror and control the phone over Wi-Fi or USB, with sound
- Get its notifications on the Mac, even with the phone window closed
- Copy and paste text and images, and drop files onto the phone
- Send photos, files and links from the phone's Share menu to the Mac
- Answer phone calls on the Mac (experimental)

## What you need

- A Mac with Apple silicon (M1 or newer) and macOS 14 or newer
- A phone with Android 11 or newer
- A USB cable, for the first-time setup

It was built and tested with one phone, on macOS 26. Other phones and macOS versions should work, but some features may not. Calls are the least certain, and need Android 13 or newer.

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

1. **Plug in your phone.**
2. **Turn on developer options.** In the phone's Settings, open **About phone** (on Samsung, then **Software information**) and tap **Build number** 7 times.
3. **Turn on USB debugging** in **Developer options**.
4. **Install the phone tools.** The app gives you a line to paste into Terminal.
5. **Allow this Mac** when the phone asks.
6. **Go wireless**, so you can unplug the cable. Or keep using the cable.
7. **Add Send to Mac** to the phone's Share menu, if you want it.

macOS may also ask about notifications and finding devices on your network. Allow both. It asks for the microphone only if you turn on calls.

## Using it

My Phone lives in the menu bar, under the phone icon. Closing the phone window keeps notifications coming.

| To do this | Do this |
|---|---|
| Back, Home, recent apps | Use the bar under the phone |
| Volume, lock, phone screen off | Right-click the phone |
| Move the phone | Drag the bar under it |
| Send a file to the phone | Drop it on the phone; it goes to **From Mac** in the phone's storage |
| Send something to the Mac | Share > **Send to Mac** on the phone; files go to **My Phone** in your home folder |
| Answer calls on the Mac | Turn on **Calls on this Mac** in the menu bar |

## If something's wrong

- **Can't turn on debugging (Samsung):** turn off **Auto Blocker** in **Settings > Security and privacy**.
- **Can't find your phone:** check that Wireless debugging is on and both are on the same Wi-Fi. Android can turn it off after a restart or on a new network.
- **The phone asks to allow wireless debugging on a new network:** tap **Cancel**, unless it's one you trust and use with your Mac.
- **Changing phones, or pairing again:** close the phone window, then choose **Set up a phone** in the menu bar.

## Safety

Pairing gives the Mac a lot of control over the phone: it can see the screen, tap, read notifications, copy files and install apps. Only pair a Mac you own.

- Leave wireless debugging off on public Wi-Fi.
- To remove a Mac, open **Wireless debugging** on the phone, tap the Mac's name and choose **Forget**. If you used a cable, also choose **Revoke USB debugging authorizations** in Developer options.
- My Phone has no account or server. It talks to the phone directly.

## Build it yourself

With [Homebrew](https://brew.sh) installed:

```
./build.sh install
```

It installs anything else it needs, then puts My Phone in Applications and opens it. `./build.sh share` makes a zip to send to someone.

[AGENTS.md](AGENTS.md) explains how the code works, for coding agents and people.

My Phone uses [scrcpy](https://github.com/Genymobile/scrcpy) to show and control the phone.

## License

[MIT](LICENSE). The "disconnected" icon in the built app comes from scrcpy, which uses the [Apache License 2.0](https://github.com/Genymobile/scrcpy/blob/master/LICENSE).
