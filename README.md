<p align="center">
  <img src="docs/hero.svg" width="100%" alt="Antcloud for the Mac: a dial fills up to 118 hours, a lever is pulled, and the cloud PC turns on.">
</p>

<p align="center">
  <img alt="macOS 26 or later" src="https://img.shields.io/badge/macOS_26+-0f1413?style=for-the-badge&logo=apple&logoColor=eef3f2">
  <img alt="Apple silicon" src="https://img.shields.io/badge/M1_or_newer-0f1413?style=for-the-badge&logo=apple&logoColor=3dd6c4">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-0f1413?style=for-the-badge&logo=swift&logoColor=f05138">
  <img alt=".NET 10" src="https://img.shields.io/badge/.NET_10-0f1413?style=for-the-badge&logo=dotnet&logoColor=9a7bff">
  <img alt="Next.js" src="https://img.shields.io/badge/Next.js-0f1413?style=for-the-badge&logo=nextdotjs&logoColor=eef3f2">
  <img alt="React" src="https://img.shields.io/badge/React-0f1413?style=for-the-badge&logo=react&logoColor=61dafb">
  <img alt="TypeScript" src="https://img.shields.io/badge/TypeScript-0f1413?style=for-the-badge&logo=typescript&logoColor=4a9eff">
  <img alt="Go" src="https://img.shields.io/badge/Go-0f1413?style=for-the-badge&logo=go&logoColor=00add8">
  <img alt="Qt 6" src="https://img.shields.io/badge/Qt_6-0f1413?style=for-the-badge&logo=qt&logoColor=41cd52">
  <img alt="C++" src="https://img.shields.io/badge/C++-0f1413?style=for-the-badge&logo=cplusplus&logoColor=6aa5d9">
  <img alt="FFmpeg" src="https://img.shields.io/badge/FFmpeg-0f1413?style=for-the-badge&logo=ffmpeg&logoColor=5cb85c">
  <img alt="Tailscale" src="https://img.shields.io/badge/Tailscale-0f1413?style=for-the-badge&logo=tailscale&logoColor=eef3f2">
</p>

Antcloud rents you a gaming PC in the cloud. There was no Mac app for it, so this is one: it starts the PC, waits in line for you, streams it in full screen, and keeps an eye on your hours.

> [!NOTE]
> This is an independent app. It is not made, checked or supported by the Antcloud company. You need your own Antcloud account and plan.

<p align="center">
  <img src="docs/tour.webp" width="100%" alt="A half-minute tour: signing in, asking Vega for 1440p, starting the PC, streaming, and the history page.">
</p>

## What it does

**Your hours, as a fuel gauge.** The dial shows what is left of your plan, when it resets, and whether you will make it at the pace you play.

**One lever starts the PC.** When every server is full it waits in line and starts your PC by itself when it is your turn.

**A real full-screen stream.** Up to 4K and up to 240 frames a second, decoded by the Mac's own video chip, on its own desktop. Swipe with three fingers to go back to your Mac.

**Leave without losing your place.** Keep the PC on while you are away, with a timer that turns it off, or stop it right there.

**Record and take screenshots.** With the PC's sound and your microphone, straight from the stream, so nothing else on your screen ends up in the video.

**Copy here, paste there.** Text you copy goes both ways, your microphone works in the PC, and your games are one click on the first page.

**A speed test that gives advice.** It measures your connection and offers the settings that fit it.

**Vega.** She sits in the title bar and knows your numbers. Ask how much time you have, or say "make it 1440p". She asks before she changes anything, and she looks away while you type your password.

<table>
  <tr>
    <td width="50%"><img src="docs/home.webp" alt="Home: the dial, the lever and your games"></td>
    <td width="50%"><img src="docs/vega.webp" alt="Vega's panel under the title bar"></td>
  </tr>
  <tr>
    <td><img src="docs/streaming.webp" alt="While streaming: delay, picture, data rate, and the recorder running"></td>
    <td><img src="docs/history.webp" alt="History: hours a day and every session"></td>
  </tr>
  <tr>
    <td><img src="docs/speed-test.webp" alt="Speed test with a suggested setting"></td>
    <td><img src="docs/picture.webp" alt="Picture and stream settings"></td>
  </tr>
  <tr>
    <td><img src="docs/sign-in.webp" alt="Sign-in page with Vega on top of the card"></td>
    <td><img src="docs/error.webp" alt="An error page that says what happened and what to do"></td>
  </tr>
</table>

<sub>The user and the games in these pictures are made up.</sub>

## Install

You need a Mac with an Apple chip, macOS 26 or later, and an Antcloud account with a plan.

1. Download `Antcloud-for-Mac.dmg` from the [latest release](../../releases/latest) and open it.
2. Double-click **Antcloud**. macOS blocks it the first time, because it does not come from the App Store. Press **Done**.
3. Open **System Settings, Privacy & Security**, scroll down to "Antcloud was blocked" and press **Open Anyway**.
4. A small game opens. Push the cartridge into the console: that is the installer.

Sign in with your Antcloud account. If macOS asks about the Keychain, choose **Always Allow**: that is where your sign-in is kept.

## Keys in the stream

Hold <kbd>⌃ Control</kbd> <kbd>⌥ Option</kbd> <kbd>⇧ Shift</kbd> and press

| Key | What happens |
|:-:|---|
| <kbd>Q</kbd> | Leave the stream |
| <kbd>L</kbd> | Lock the mouse for games, or free it |
| <kbd>X</kbd> | Full screen on or off |
| <kbd>V</kbd> | Type what you copied on the Mac |
| <kbd>M</kbd> | Microphone on or off |
| <kbd>S</kbd> | Show the live numbers |

In the launcher window, <kbd>⌘</kbd> <kbd>K</kbd> asks Vega and <kbd>⌘</kbd> <kbd>/</kbd> lists every shortcut.

## How it fits together

<p align="center">
  <img src="docs/parts.svg" width="100%" alt="The Swift window shows the pages and runs the engine. The engine starts the stream window and the link. All three reach the cloud PC.">
</p>

Each part lives in its own folder under [`mac`](mac). They talk to each other in plain JSON lines, so any one of them can be replaced or tested alone.

## Build it yourself

```bash
brew install qt go node dotnet@10
git clone <this repository> && cd <its folder>/mac
./build.sh --test
```

You also need Xcode 26. The app lands in `mac/build/app.noindex/Antcloud.app`. The details, and what to know before changing something, are in [`mac/README.md`](mac/README.md).

The pictures on this page are drawn from the real pages with a made-up user: see [`mac/tools/readme`](mac/tools/readme).

## Your data

Your email address and password go to Antcloud's servers and nowhere else, and the password is never saved. Recordings, history, settings and logs stay on your Mac. There are no ads and no usage reports. The speed test uses Cloudflare's public test server.

## Thanks and licences

The stream window in [`mac/stream`](mac/stream) is a fork of [Moonlight](https://github.com/moonlight-stream/moonlight-qt) and stays under the [GPL 3.0](mac/stream/LICENSE). What was changed is in [`CLIENT_FORK.md`](mac/stream/CLIENT_FORK.md). The link is built on [Tailscale's tsnet](https://github.com/tailscale/tailscale), and the app also stands on Qt, FFmpeg, SDL, OpenSSL and Opus. The full list is in [`licenses.md`](mac/pages/public/legal/licenses.md).

No licence has been chosen for the other parts yet, so all rights to them are reserved. The Antcloud and Moonlight names and marks belong to their owners.
