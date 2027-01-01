<p align="center">
  <img src="docs/hero.svg" width="100%" alt="Antcloud for the Mac, under a night sky with a pixel planet: a dial fills up to 118 hours, a lever is pulled, the cloud PC turns on, and Vega pops up to help.">
</p>

[Antcloud](https://antcloud.co) rents you a gaming PC in the cloud. On a Mac it only offers the browser, so this is a real app for it: it starts the PC, waits in line for you, streams it in full screen, and keeps an eye on your hours.

**You need** a Mac with an Apple chip (M1 or newer), macOS 26 or later, and your own Antcloud account with a plan. The app itself costs nothing.

**[Download for Mac](../../releases/latest/download/Antcloud-for-Mac.dmg)** · [Install](#install) · [Questions](#questions) · [Build it yourself](#build-it-yourself)

**Mac:** ready to download. **Windows:** in progress. Only the Mac app is here for now; the Windows app will follow in this same place.

> [!NOTE]
> This is an independent app. It is not made, checked or supported by the Antcloud company.

<p align="center">
  <img src="docs/tour.webp" width="100%" alt="A short tour: the hours fill up, Vega is asked for 1440p, the PC starts, the stream runs, and the history page.">
</p>

## What it does

**A real full-screen stream.** Up to 4K and 120 frames a second, as far as your plan and your internet allow, on its own desktop. Swipe with three fingers to go back to your Mac. Or shrink it to a small window that stays on top while you do something else.

**Vega, who uses your PC for you.** Press <kbd>⌃ Control</kbd> <kbd>⌥ Option</kbd> <kbd>Space</kbd> from anywhere, or click her in the title bar, and type or say what you want: "Open Steam and install Hades", "Set the volume to 30", "Turn on dark mode". She looks at the picture of your cloud PC and does it step by step with the mouse, like you would: she sees the screen, clicks and types, opens and moves windows, drags sliders, fills in forms, finds, renames and moves files, looks things up on the web, learns routines you teach her (say, "gaming mode"), and tells you when something on the screen is ready. Say "use only the mouse" and she keeps to it, or "show me how" and she points at the next click. Move the mouse and she stops. She also knows your hours and your picture settings, and answers those at once.

**Two ways to talk to Vega.** Under **Who does the work** in **Settings > Vega**, pick the way that fits you:

- **Google Live only.** Fast. The live voice sees your PC and does everything itself. Needs only a Google key.
- **Google Live and assistant.** The live voice does the quick things and gives long, hard jobs to your assistant. Slower, but more thorough. Needs a Google key and an assistant model.

What you type to Vega always goes to the assistant, whichever way you pick. New to her? Read [your first evening with Vega](docs/vega-guide.md).

**Two ways to say yes.** Under **How Vega asks** in **Settings > Vega**, pick **Normal** and Vega shows you what she will do and waits for your click on Go ahead, or pick **Full Jarvis mode** and while you talk to her she asks out loud and your spoken yes is enough. Anyone the microphone hears can say yes, so use Jarvis mode when you are alone or wear a headset; paying still needs words like "yes, buy it", and what you type is still confirmed with a click.

- **You bring the AI.** Open **Settings > Vega**, add a service with its key, and she picks a fitting model. OpenAI, Anthropic, Google Gemini, OpenRouter, CommandCode and models on this Mac (Ollama) are ready to pick, and any other service that speaks the OpenAI or Anthropic format works too. You pay that service, if it charges.
- **She asks first** before risky things: anything that costs money, deletes, sends or installs something, or turns the PC off. Passwords, codes, payment data and captchas are yours: she waits while you do them, then goes on. She can still make mistakes, so keep an eye on her.
- **Private by design.** She is off until you turn her on. Pictures of the cloud PC's screen go to the service you choose while Vega works. With live talk, pictures of the cloud PC's screen and your voice go to the live voice's company (Google, or OpenAI if you pick it) while you talk. With a free Google key, Google may use them to improve its products. She can't see your Mac and needs no screen-recording or accessibility permission. Keys stay in the Keychain.

**Your hours, as a fuel gauge.** The dial shows what is left of your plan, when it resets, and whether you will make it at the pace you play.

**One lever starts the PC.** When every server is full it waits in line and starts your PC by itself when it is your turn.

**Ready when you are.** Pick a time, once or on days of the week, and the PC is on when you sit down. If you don't come, it turns itself off.

**Leave without losing your place.** Keep the PC on while you are away, with a timer that turns it off, or stop it right there.

**Record and take screenshots.** With the PC's sound and your microphone, straight from the stream, so nothing else on your screen ends up in the video.

**Instant replay.** Something great just happened? One shortcut saves the last 30 seconds to 2 minutes as a video. It is off until you turn it on.

**Its own settings for each game.** A shooter can run fast at 1080p and a slow game sharp in 4K. If your connection gets weak, the app offers a lighter picture, or changes it by itself if you allow it.

**Talk, and type what you copied.** Your microphone works in the PC, and one shortcut types your copied text there.

**Files both ways.** Drag files onto the app or the stream, and they land on the PC in Downloads, in the folder From Mac. What you put into Downloads, To Mac on the PC comes to Downloads, From PC on your Mac. And the PC can turn itself off when your Steam or Epic downloads finish. Both need the [helper](#questions).

**A widget and Siri.** Your hours sit on your desktop as a little space game, and "Start my PC in Antcloud" works by voice.

**A speed test that gives advice.** It measures your connection and offers the settings that fit it.

<table>
  <tr>
    <td width="50%"><img src="docs/home.webp" alt="Home: the dial, the lever and your games"><br><sub><b>Home.</b> Your hours, and the lever that starts the PC. The games are an <a href="#questions">extra</a>.</sub></td>
    <td width="50%"><img src="docs/vega.webp" alt="Vega's panel under the title bar"><br><sub><b>Vega.</b> How long you can play each day.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/starting.webp" alt="Starting: four steps from checking to connecting, with the time so far"><br><sub><b>Starting.</b> You see what it is doing, and for how long.</sub></td>
    <td><img src="docs/streaming.webp" alt="While streaming: delay, picture, data rate, and the recorder running"><br><sub><b>Streaming.</b> How well it runs, and the recorder.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/kept-on.webp" alt="The PC stays on while the stream is hidden, with a timer that turns it off"><br><sub><b>Kept on.</b> Away for a while, with a timer.</sub></td>
    <td><img src="docs/speed-test.webp" alt="Speed test with a suggested setting"><br><sub><b>Speed test.</b> One button uses the best setting.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/history.webp" alt="History: hours a day and every session"><br><sub><b>History.</b> Every session, and the data it used.</sub></td>
    <td><img src="docs/error.webp" alt="An error page that says what happened and what to do"><br><sub><b>When something fails.</b> What happened, and what to do.</sub></td>
  </tr>
</table>

<sub>The pictures are drawn from the real pages. The user and the games in them are made up.</sub>

## Install

1. [Download `Antcloud-for-Mac.dmg`](../../releases/latest/download/Antcloud-for-Mac.dmg) (about 100 MB) and open it.
2. Double-click **Antcloud**. macOS says **"Antcloud" Not Opened**, because Apple has not checked this app. Press **Done**, not Move to Trash.
3. Open **System Settings > Privacy & Security** and scroll down to **Security**. Next to **"Antcloud" was blocked to protect your Mac**, press **Open Anyway**, confirm, and enter your Mac password. The button is there for about an hour after step 2.
4. A small game opens: that is the installer. Drag the cartridge into the console, or press the space bar. When the television shows PRESS START, click or press Space.
5. Sign in with your Antcloud account and start the PC. When it is ready, press **Connect**.

macOS makes you do step 3 because Apple can't vouch for the app. [Apple warns about it](https://support.apple.com/en-us/102445) for good reason: only do this for apps you trust. The source is all here, and you can [build the app yourself](#build-it-yourself) instead.

### What macOS may ask later, and why

| When | macOS asks about | What it is for |
|---|---|---|
| The app has something to tell you | Notifications | Your PC is ready, your hours run low, or the stream broke. Your choice. |
| You connect | Local network | Reaching your cloud PC. Allow it. |
| You turn on the microphone, record with it, or talk with Vega | Microphone | Your voice, only while it is on. |
| You share copied text with the PC | Pasting from other apps | Reading what you copied. |
| You installed a new version | Keychain | Your sign-in is kept there. Enter your Mac password and choose **Always Allow**. |

If you said no and changed your mind, look in **System Settings** under **Privacy & Security** or **Notifications**. The app never asks to control your Mac or to record your screen.

## Keys in the stream

Hold <kbd>⌃ Control</kbd> <kbd>⌥ Option</kbd> <kbd>⇧ Shift</kbd> and press

| Key | What happens |
|:-:|---|
| <kbd>Q</kbd> | Leave the stream |
| <kbd>L</kbd> | Lock the mouse for games, or free it |
| <kbd>X</kbd> | Full screen on or off |
| <kbd>P</kbd> | Small stream on or off |
| <kbd>V</kbd> | Type what you copied on the Mac |
| <kbd>M</kbd> | Microphone on or off |
| <kbd>S</kbd> | Show the live numbers |
| <kbd>R</kbd> | Save an instant replay, when it is on in Settings |

In the launcher window, <kbd>⌘</kbd> <kbd>K</kbd> asks Vega and <kbd>⌘</kbd> <kbd>/</kbd> lists every shortcut. When Vega is on in Settings > Vega, <kbd>⌃ Control</kbd> <kbd>⌥ Option</kbd> <kbd>Space</kbd> opens it from anywhere.

## Questions

**What does it cost?** The app is free and has no ads. You pay Antcloud for the PC: in December 2026 that was ₹699 a month for 50 hours or ₹999 for 150. See [their prices](https://antcloud.co/pricing). Vega is free too: you pay your own AI service for what it uses, if it charges, and a model running on your Mac costs nothing.

**Will it run on my Mac?** Choose Apple menu > About This Mac. It must say M1 or newer, and macOS 26 or later. There is no version for older macOS or for Intel Macs. A Windows app is in progress and not here yet.

**Where does my data go?** Your email address and password go to Antcloud's servers and nowhere else, and the password is never saved. Recordings, history, settings and logs stay on your Mac. There are no usage reports. The speed test uses Antcloud's and Cloudflare's servers. When Vega is on, pictures of the cloud PC's screen and the words you type go to the AI service you add in Settings > Vega for your assistant. With live talk, pictures of the cloud PC's screen and your voice go to the live voice's company (Google, or OpenAI if you pick it) while you talk. With a free Google key, Google may use them to improve its products. Your keys stay in the Keychain, listening stays on your Mac unless you pick a service for it, and what Vega remembers from tasks and routines stays on your Mac. What a service does with what it gets is ruled by its own terms.

**What is the helper?** A small program on the cloud PC. With it you can copy and paste both ways, send files, see your games on Home, and have the PC turn off after a download. **Settings > PC helper** walks you through it: you paste one line into the PC, then sign in on both sides with the same free [Tailscale](https://tailscale.com) account, which carries everything. Windows may ask about its firewall; the helper works with either answer. Its source is in [`mac/link`](mac/link). Everything else works without it. Vega also uses the helper, when it is set up, to open apps, folders and settings on the PC, to work with files, and to fill in boxes on forms.

**How do I get a new version?** The app does not update itself. When the [latest release](../../releases/latest) is newer than yours, quit Antcloud and install the new disk image like the first one. macOS blocks each new version once.

**Something does not work.**
- No **Open Anyway** button? Double-click the app again, then look within the hour.
- Is Antcloud open on another computer? Close it there. Only one at a time can use the PC.
- The stream stutters or is blurry? Run the speed test and use the setting it offers.
- Anything else about the app: **Settings > Help and logs** shows what happened, and you can [tell me here](../../issues). My page is public, so leave out your email address.
- Your plan, a payment or the cloud PC itself: write to Antcloud, support@antcloud.co.

**How do I remove it?** Sign out in **Settings > Account**, which also deletes your sign-in from the Keychain. Remove your AI services and your TinyFish key in **Settings > Vega**, which deletes them from the Keychain. Quit Antcloud and drag it from Applications to the Trash. To remove the rest, choose Go > Go to Folder in the Finder and delete the folders `Antcloud` and `AntcloudLink` in `~/Library/Application Support`, and `Antcloud` in `~/Library/Logs`. Your recordings are in Movies, in the folder Antcloud.

## How it fits together

<p align="center">
  <img src="docs/parts.svg" width="100%" alt="The Swift window shows the pages and runs the engine. The engine starts the stream window and the link. All three reach the cloud PC.">
</p>

Each part lives in its own folder under [`mac`](mac) and can be tested alone.

## Build it yourself

You need [Homebrew](https://brew.sh) and Xcode 26 or later. Open Xcode once, so that it can finish installing. Then:

```bash
brew install qtbase qtdeclarative qtsvg go node dotnet@10
git clone https://github.com/SKgiet2021/antcloud-launcher.git
cd antcloud-launcher/mac
./build.sh
```

The app lands in `mac/build/app.noindex/Antcloud.app`. `./build.sh --test` runs all tests first; quit Antcloud before that. Xcode 26.3 also runs on macOS 15.6, but nobody has tried the build there, and the finished app opens only on macOS 26 or later. The details, and what to know before changing something, are in [`mac/README.md`](mac/README.md).

## Thanks and licences

The stream window in [`mac/stream`](mac/stream) is a fork of [Moonlight](https://github.com/moonlight-stream/moonlight-qt) and stays under the [GPL 3.0](mac/stream/LICENSE). What was changed is in [`CLIENT_FORK.md`](mac/stream/CLIENT_FORK.md). The link is built on [Tailscale's tsnet](https://github.com/tailscale/tailscale), and the app also stands on Qt, FFmpeg, SDL, OpenSSL and Opus. Vega's list of known AI models comes from [models.dev](https://github.com/sst/models.dev) (MIT licence). The full list is in [`licenses.md`](mac/pages/public/legal/licenses.md).

No licence has been chosen for the other parts yet, so all rights to them are reserved. The Antcloud and Moonlight names and marks belong to their owners.
