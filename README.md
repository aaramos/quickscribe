# QuickScribe

Hold a hotkey, talk, let go, and clean text appears wherever you're typing. By default
it runs entirely on Apple's own technology, on your Mac. There's no engine to install, no
Python, no third-party code and no AI model to download with the app. Optionally, any
route can point at your own OpenAI-compatible service instead (see below).

## What it needs

- An Apple Silicon Mac on macOS 27
- Apple Intelligence turned on, for AI cleanup. Without it, dictation still works, with
  only the basic tidy-up.
- Microphone permission.
- Permission to paste into other apps. Its name in **System Settings > Privacy & Security**
  is **System & App Protection Override** on macOS 27.3 and later, and **Device Control and
  Data Access** on 27.0 to 27.2. It is what older versions of macOS called Accessibility.
  The page called Accessibility on 27.3 is for assistive apps, not QuickScribe.
- Input Monitoring only if the setup window asks for it. Most Macs should not need it.
- Screen & System Audio Recording, only if you add a screen picture to a question in Ask.
- Not Full Disk Access. QuickScribe never needs it.

## Install

1. Open `QuickScribe.dmg` and drag the app to Applications.
2. Open it from Applications. macOS asks once whether to open an app downloaded from the
   internet: click Open. From version 2.2 on, QuickScribe is signed with an Apple
   Developer ID and notarised by Apple, so there is no Open Anyway step. (Version 2.1.1
   and earlier were not: macOS blocks those the first time, and **Open Anyway** in System
   Settings lets them through.)
3. The setup window walks you through the permissions above, then lets you try a
   dictation. Open it again any time with **Check Setup…** in the menu. If the
   menu bar says hotkeys are off but QuickScribe already looks switched on in System
   Settings, remove it with the minus button and add it again. A switch can look on
   while it does not apply, usually after an older copy of the app. If a permission is
   lost later, the setup window comes back and shows only what is missing.
4. Look for the icon in the menu bar. After setup there's no window.

To build the installer yourself, run `app/make_installer.sh`.

## How to use it

- Hold **⌃⌘** to talk and release to insert. Press any other key or Esc to cancel.
- Pick a mode with **⌃⌘1** Polish, **⌃⌘2** Concise, **⌃⌘3** Active Voice or **⌃⌘4** Prompt
  Enhancer, from the **Mode** submenu in the menu bar, or by saying "switch to concise" at
  the start of a dictation. The submenu's title shows the mode in use.
- **Prompt Enhancer** is for talking to an AI chat box: say what you want, and it inserts
  a clear, complete prompt in place of your words. It never answers the request itself.
  It writes more than a cleanup does, so it may take a few seconds longer.
- Hold **⌃⌘⇧** to Rewrite one dictation.
- Edit each mode's instructions (including **Rewrite**) under **Refine Prompts** in **Settings…**, and try them on sample text there.

## Ask Mode (optional)

**Ask Mode** is off until you turn it on. Hold a key, ask out loud, and the answer appears in a small floating window. Apple's model on this Mac answers with nothing to set up, or you can use your own local, Tailscale, or HTTPS cloud OpenAI-compatible AI server.

- **Quick Ask:** Hold **Control + Option (⌃⌥)**, speak, and release to polish your request and stream the answer right away.
- **Review Ask:** Hold **Control + Option + Shift (⌃⌥⇧)**, speak, and release to review, edit, or add attachments before sending.
- **Apple's model:** Runs on this Mac and is the starting choice if you have no server. It suits quick questions, rewriting and explaining. It can get facts wrong, can't look things up unless you add a web tool, and holds only a few pages at once, so long search results are shortened and the window says so. Your existing server stays selected.
- **Multi-turn conversations:** Follow-up questions (typed or spoken) stay right inside the open window with full session context until you close it.
- **Adaptive Light & Dark Mode:** Follows your Mac's current appearance live.
- **Minimalist Thinking trace:** Shows a quiet live preview while the model reasons, then folds cleanly into a single expandable summary row once the answer begins.
- **Multiple AI servers & Tailscale:** Switch manually between named servers (this Mac, Tailscale `100.64.x.x` / `*.ts.net`, or HTTPS cloud endpoints) without ever silently falling back to the cloud. All API keys stay in macOS Keychain.
- **MCP tools & Time/Location:** Connect Streamable HTTP MCP tool servers (such as Web Search or Weather) and optionally share current time and city for local questions. Both are off until you turn them on.
- **Response telemetry:** Shows a compact speed, token, and timing summary beneath each completed answer (with hover breakdown).
- **Ask about your screen:** Click **Add screen** in the Ask window, or **Ask About Screen** in the menu bar, then pick the entire screen or one window in macOS's own picker. QuickScribe takes one picture, shows it to you with where it will go, and sends it only with your question. It is never saved to disk and is gone when you close the chat. Models that can't see pictures get the words on screen, read on this Mac. Follow-ups send the picture again so the model can still see it.
- **Whole windows:** **Whole Window (Scrolls)…** scrolls the window you pick from top to bottom, up to 20 screens, then puts it back where it was. Press Esc to stop early. It uses the permission QuickScribe already has for typing into apps. Models get all the words, and ones that can see get pictures of the first 8 screens. Apple's model can't hold a long page, so it gets the parts that best match your question.
- **Files & vision:** Attach or drag in images and text files; vision-capable models are detected automatically.

Turn Ask Mode on at the end of setup, or under **Settings…** in the menu bar.

## Updating

The app checks GitHub at launch and once a day. When a newer version is out you get one
short notice on screen, and the menu grows an **Install version X and Relaunch** item,
with **What's New in version X…** beside it for the release page. One click on Install
downloads the new version, checks that it is signed by the same "QuickScribe Release"
certificate as the copy you are running, replaces the app in Applications and reopens
it. Nothing downloads until you click. The notice never interrupts a dictation, and
Install waits until you are not recording. If anything goes wrong (no network, a
damaged download, a signature that does not match, no permission to write to
Applications) the installed app is left exactly as it was and the release page opens,
so you can update by hand: quit the app, drag the new disk image's app to Applications,
and reopen.

A copy on version 2.0.2 or earlier can only tell you a new version is out. Install the
next version by hand from its disk image, once; from then on updates are one click.

Version 2.2 changed the signature from a self-made certificate to an Apple Developer ID.
A copy on 2.1.1 or earlier accepts only the old signature, so it cannot install 2.2 or
later by itself: it opens the release page instead. Quit QuickScribe, download the disk
image, drag the app to Applications to replace the old one, and reopen it, once. macOS
sees a new signer, so it asks for its permissions again, and for your
password if you saved an API key. From 2.2 on, updates are one click again. A copy you built yourself from source, signed ad-hoc, also gets the release-page
link only, because there is no steady signature to check a download against.

Coming from version 1.0, the old app is named QuickScribe Native, not
QuickScribe: after installing this version, quit QuickScribe Native and drag it to the
Trash, or you will have both apps. After an update macOS may ask for permissions again; switch
them back on if the hotkeys go quiet. If a switch already looks on but the hotkeys are
dead, remove QuickScribe from that list with the minus button and add it again. Your settings and edited prompts survive the update. From 2.2 on, releases are signed with one Apple Developer ID, so an update is the same app to macOS; coming from v1.0, which had a throwaway signature, means granting permissions again once, whatever the signature. If you saved an API key,
macOS may ask for your password after an update so QuickScribe can read it: choose
Always Allow.

## Your own service (optional)

By default everything runs on Apple's on-device models and no words leave the Mac.
Settings can point speech, cleanup, or both at any OpenAI-compatible address you run
(`/v1`). Set the address, add an API key if your service needs one (kept in the Keychain),
and press Test Connection: it says how many speech and clean up models the service has.
The models themselves are picked in the menu bar, from the **Speech Model** and **Clean Up
Model** submenus, which always list Apple Native first. Speech and cleanup are independent,
so any mix of Apple and your server works, and a choice applies from the next dictation.
With no address set, only Apple Native is offered.

If the address is not on this Mac or your local network, your words and your key travel
to it, and they are only encrypted if the address uses https; plain http to a remote
address is refused. A non-local address also shows a warning on screen.

What always leaves the Mac, even with no address set: a plain HTTPS question to GitHub's
release API ("is there a newer version?") at launch and once a day, carrying nothing but
the app name and version. No words, no audio. Like any web request, it lets GitHub see
your network address. When you choose Install, the app also downloads that release's
`QuickScribe.zip` from GitHub, with the same name-and-version header.

In Ask Mode, questions to Apple's model stay on this Mac. Questions to a server go to that
server, with any files and screen pictures you add. Tools you turn on, such as web search, get what the model looks up, whichever
model you use.

If you turn on Ask Mode and **Share current time and location**, your local time and city
(never coordinates) go to the active AI model or server with each question. Unless you type a
location or allow Mac Location, the app asks `ipwho.is` for the city, at launch and as
needed while you use Ask, and that service sees your network address.

Don't run it alongside the original QuickScribe. Both use the same hotkey, so this one
refuses to record and says why.

## How it works

| Step | Apple technology |
|---|---|
| Speech to text | SpeechAnalyzer with SpeechTranscriber, on-device |
| Cleanup | Foundation Models, Apple's on-device model |
| Everything else | AVFoundation, AppKit, Swift |

1. **Basic tidy-up.** Simple rules remove clear fillers ("um", "uh"). They can't reword
   anything and need no AI.
2. **AI cleanup.** Apple's model applies the chosen mode's instructions.
3. **Safety check.** Apple's model sometimes answers a dictated question or obeys a
   dictated command, such as "write me a poem". If the result adds numbers or names you
   never said, turns a question into a statement, or changes too much of the text, it's
   thrown away.
4. **Your words always arrive.** If the model refuses, takes too long, is unavailable or
   fails the check, the tidied text is inserted and the overlay says so.

Apple's on-device cleanup may leave some self-corrections in, and an inference server may handle them better.

If nothing that accepts text has focus, the cleaned-up text goes on the clipboard instead
and the overlay says so. With Apple's models (the default) dictated text never leaves the
Mac, never goes in the logs, and isn't saved: there is no history. If you set a custom
service in Settings, only the routes you switched to your server go to that address. Edited
prompts are saved in `~/Library/Application Support/QuickScribe/prompts.json`.

## Build and test

```bash
cd app && swift test
```

```bash
cd app && ./build_app.sh
```

The app lands in `app/build/QuickScribe.app`. To rename it, change `AppInfo.swift`.
The installer disk image is built by `app/make_installer.sh`. Both sign ad-hoc by
default, so anyone can build from source with no certificate and nothing to set up.

Releases are signed with an Apple Developer ID and notarised by Apple, which is what
lets a download open without the first-open block. That needs a paid Apple Developer
membership: `app/make_release.sh` signs with the "Developer ID Application" certificate
in the keychain, with the hardened runtime, sends the app and the disk image to Apple,
and staples Apple's answer to both. macOS recognizes updates from the same developer
team as the same app, which is what lets permissions survive an update, and the in-app
installer accepts only a download signed by that team.

Without the membership, a fork can still share one steady signature across its own
releases: `app/make_signing_identity.sh` creates a self-made "QuickScribe Release"
certificate in the login keychain once, free, with no Apple account, and
`CODESIGN_IDENTITY="QuickScribe Release" ./make_release.sh` builds with it. That keeps
updates and permissions working, but it does not remove the first-open block, and it
changes no system trust settings. Releases up to 2.1.1 were made this way.

`app/make_release.sh` builds and checks everything a release publishes (the disk image
and the `QuickScribe.zip` the in-app installer uses) and publishes nothing;
`app/rehearse_update.sh` runs a whole one-click update on this Mac against a local feed.
The release steps are in [RELEASING.md](RELEASING.md).

`eval/` runs 50 scripted dictations, spoken by Apple's text-to-speech voice, through
the app's own speech and cleanup paths. See `eval/README.md`.
