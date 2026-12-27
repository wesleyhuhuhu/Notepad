# Wesley's Local LLM for iPhone and iPad

The website as a native app: SwiftUI screens, UIKit gestures and text input, and a Metal shader for
the orb. It talks to the same bridge, with the same ways to sign in, and changes nothing on the PC.

## Install it (free Apple ID)

You need a Mac or a Windows PC, a cable for the first install, and iOS 18 or later.

1. Get `WesleysLLM.ipa` (GitHub: Actions, the newest "iOS app" run on `ios-app`, artifact `ipa`).
2. Install [Sideloadly](https://sideloadly.io). On Windows it also needs Apple's iTunes and iCloud from
   Apple's website (not the Microsoft Store versions).
3. Connect the iPhone and unlock it, tap Trust on it, drag the .ipa into Sideloadly, enter your Apple ID
   and press Start. Sideloadly signs the app with your Apple ID; the .ipa itself isn't signed.
4. On the iPhone: Settings, General, VPN & Device Management: trust your Apple ID. Then Settings,
   Privacy & Security, Developer Mode: turn it on and restart.
5. Open the app and type your name. With an access token (`accessToken` in `bridge/config.json`): press
   Continue, then **This is my name**, and enter it. Everyone else pastes the invite link they were sent.

On a Mac with Xcode 26 you can leave Sideloadly out: open `WesleysLLM.xcodeproj`, choose your Apple ID as
the team under Signing & Capabilities, pick the iPhone at the top and press Run. Your Apple ID then only
goes to Apple. Press Run again each week.

With a free Apple ID the app stops opening after 7 days until it is installed again. Sideloadly can do
that by itself over Wi-Fi ("Automatic app refresh") while the computer is on; on a Mac, first turn on
"Show this iPhone when on Wi-Fi" for the phone in Finder. Chats are on the PC and
settings stay on the phone, so nothing is lost. A free Apple ID allows 3 sideloaded apps at a time.

## What differs from the website

- A menu that opens on hover or right-click on a computer opens here when you hold: chats (rename,
  delete), messages and replies (copy, select text, share).
- Notifications: iOS pauses apps about 30 seconds after they leave the screen. The app keeps listening
  that long, then iOS wakes it now and then to check. Real push needs a paid Apple developer account.
  Replies are written on the PC and never depend on the app staying open.
- An invite or sign-in link opens the website, not the app: paste it on the app's first screen.
- A setup link looks like `wesleysllm://setup?bridge=https://your-pc.your-tailnet.ts.net`.

## Build and test

Needs Xcode 26 on a Mac: open `WesleysLLM.xcodeproj`. Without one, push to `ios-app`: GitHub builds the
.ipa and runs `UITests` in a simulator against the real bridge, with a stand-in model and computer
(`node ios/standin/rig.mjs`). The run's `shots-…` artifacts have a screenshot of each screen.

| Folder | What's in it |
| --- | --- |
| `WesleysLLM/Core` | Connection, chats, Codepad events, models, commands, attachments, colors |
| `WesleysLLM/Format` | Markdown, code colors and formulas |
| `WesleysLLM/Views` | The screens |
| `WesleysLLM/Resources` | marked, highlight.js and KaTeX (the website's versions), and the Geist fonts |

## Licenses of what's included

marked 12.0.2 (MIT, Copyright (c) 2011-2024 Christopher Jeffrey), highlight.js 11.11.1 (BSD 3-Clause,
Copyright (c) 2006 Ivan Sagalaev), KaTeX 0.19.1 and its fonts (MIT, Copyright (c) 2013-2020 Khan Academy
and other contributors), Geist and Geist Mono (SIL Open Font License 1.1, see `OFL-Geist.txt`).
