# Skyfall

**Hands-free Mac control from the menu bar.** Start a session, ask for something, then pick up where you left off. Speech recognition, speaker matching and planning run on Apple silicon.

**[Download Skyfall for Apple silicon](https://github.com/Air-crypto/skyfall/releases/latest/download/Skyfall.dmg)** · [Release notes and checksums](https://github.com/Air-crypto/skyfall/releases/latest) · [Build from source](docs/build.md) · [Privacy](docs/privacy.md) · [Test results](docs/testing.md)

![Skyfall in the menu bar when paused and listening, with the floating controls during a task and after a reply](docs/images/skyfall.png)

Skyfall opens paused. Choose **Start Skyfall** in the menu bar for five minutes of hands-free use. A directed request from the enrolled speaker renews the timer. The overlay slips away between requests. **Stop Skyfall** switches off the microphone and releases the local engines.

## Install on macOS 27 or later

1. Download the disk image above. Open it, drag **Skyfall** into **Applications**, then eject the disk image. Launch Skyfall from Applications.
2. Review the model terms and download about 3.7 GB of local models. Allow microphone input for speech, screen recording for screen context and Accessibility for actions.
3. Choose **Start Skyfall** in the menu bar, then **Voice profile… → Start enrollment**. Read the prompts and save your voice. Try **Test my voice** with actions disabled.

Try “Open my calendar.” If Skyfall misses your voice, open the menu before speaking again. After a close miss, choose **That was me…** within 90 seconds. Check the time and confirm on your Mac only if you were the sole speaker. Repeat your request after saving. The missed command never runs automatically. **Voice profile…** shows the latest result and lets you undo a variation or use **Improve match…** for a different microphone. [Troubleshooting](docs/build.md#troubleshooting) covers common causes.

If someone else gets through, try **Voice profile… → Stricter voice match**. It pauses learned variations and can miss short requests. Use **Test my voice** to try full sentences with actions disabled. Similar voices and recordings can still pass.

The app is self-signed and has no Apple notarization. macOS may block the first launch. Check the download against the release checksum and review [Apple’s advice on opening downloaded apps](https://support.apple.com/en-us/102445) before choosing whether to proceed.

**Updates** come from this repository. Skyfall checks daily while running, verifies the signed feed and disk image, and installs while paused or when you quit. Use **More → Check for Updates…** in the menu bar or change the defaults in **Settings → About**. Keeping the same app identity and location helps macOS retain permissions. Changing editions or signing certificates can require new grants.

## Keep talking while Skyfall works

Try “Could you pull up Wikipedia in Safari real quick?” or “Open Calendar, then open Calculator, then bring up Notes.”

With the documents already open, try “Bring up the spreadsheet, then the PDF. What’s the invoice number?” A short pause after a switch can carry the verb forward to “and then the presentation.” A new voice check, the previous window and the order of the steps all have to agree. If you change windows yourself, name the next step in full.

If a step disappears after “then,” try the complete phrase, such as “then switch to the Calendar app.” A one-word destination may give Skyfall too little speech to distinguish you from somebody who joined the conversation.

In hands-free mode, Skyfall listens while acting. When two verified readings agree on a complete step, Skyfall can start an app, open a site or do a self-contained calculation while you continue. It runs one task at a time. Open **Up next** in the menu bar to see waiting tasks. Say “stop” or choose **Cancel Current Request** to cancel pending work. Earlier actions may already have happened.

Try “Open the timetable link and tell me when the ferry leaves on Friday.” With the page in front, Skyfall can follow a verified same-site link while you finish the question. You can say “Put that answer in a new TextEdit note” while it reads. The note waits for the answer and a fresh check of the source. “Go back to the original page” returns to the verified window.

For a recent form change, try “Actually, make that six instead” after entering a count, or “Never mind that last change” after checking a box. Skyfall checks the page, control and current value again. These corrections apply to the most recent supported change for up to 30 seconds. A stop cancels pending work and leaves completed actions in place.

If you turn to someone else, say their name first. Say “Skyfall” when you return to your request. Name detection is a heuristic. Overlapping voices may cause the entire request to be ignored. For a private conversation, pause from the menu bar.

If a request is unclear, local Gemma can take another pass at the wording. A proposed app or site must match your words and a destination Skyfall can verify. Give the full domain for an unfamiliar site. Your browser decides whether to reuse a tab. Form edits and sensitive actions still need a complete request.

## One task, four requests

Try this with [the fictional Studio folder](Fixtures/Studio) open in Finder.

| You say | Skyfall can |
| --- | --- |
| “Select Update.txt in this folder.” | Select the visible file in Finder. |
| “Now open it.” | Resolve the previous selection and open it in TextEdit. |
| “Where are we meeting and at what time?” | Read the revised instructions and answer “Lantern Hall at 8:35 AM.” |
| “Highlight the meeting place.” | Select “Lantern Hall” in the unchanged document. |

A follow-up can reuse a selection, a number, a table or a document reference. If the window or file changes, Skyfall checks the target again. [More examples](Examples/README.md) cover PDFs, Calculator, Numbers and browser tasks.

## What this fork adds

- **Voice enrollment.** Three samples build a speaker profile. A fourth phrase checks the match. Rejected speech segments stay out of transcription.
- **A five-minute listening window.** Audio levels, ordinary chatter, typed input and the assistant’s replies do not renew it. Locking the Mac or putting it to sleep pauses the session.
- **Short-term recall.** With **Remember for Two Hours** enabled, eligible questions, answers and facts carry across sessions and app restarts. A recalled exchange cannot authorize an action.
- **Local workflows.** Follow-up selection, schedule and table calculations, a text-only reader, and checks before acting on a different window.
- **Compact controls.** Click the orb to type, the square to cancel a task, or the menu bar to stop the whole session.

> **Experimental software.** Voice matching and intent detection can make mistakes. A replay or an instruction addressed to a friend can sound like a command. Start with **Just Show Me**, check the target before allowing actions, and stop listening when you need privacy. [See the safety limits](docs/privacy.md).

## Build from source

Requires **macOS 27 or later**, **Apple silicon**, a Swift 6.1-capable Apple toolchain and Python 3.9 or later. From a local checkout, run the following to create an ad hoc test build.

```sh
make app
make test
```

The app appears at `.build/Skyfall.app`. For regular use, [build with a stable signing identity](docs/build.md#sign-and-install), install in Applications, then complete model setup and voice enrollment. Local source builds update manually so a release cannot replace your own build.

The first build downloads a pinned upstream runtime and speaker model. Onboarding downloads Gemma and Parakeet. The [optional Qwen reader](docs/build.md#optional-document-reader) runs in a separate local process. No model weights, speech recordings, personal profiles or signing credentials ship in this repository.

## What the tests measure

| Check | Observed result | Scope |
| --- | ---: | --- |
| Planner replay | 448 / 448 requests | 160 scripted sequences on generated data |
| Request intent | 138 / 138 cases | Background speech, direct requests and follow-ups supplied as text |
| Browser logic | 686 / 686 assertions | Navigation rules and table reasoning on fixtures |
| Speaker comparison | 6 / 7 same-speaker matches · 0 / 14 other-speaker matches | Small public audio set |
| Idle pause | 300.04 s / 300.08 s | After Start / after a simulated verified request |

These are regression checks. They do not estimate success rates on arbitrary websites, real conversations or unfamiliar speakers. The [test guide](docs/testing.md) includes commands, limitations and the missed voice comparison.

## Credits

Built on **[Skyfall by Kamil Pyć and contributors](https://github.com/PycKamil/skyfall)**. Their work on the native Mac app, on-device Gemma model, voice stack and computer control made this fork possible. The starting point was [v0.3.1 at `0a81ba1`](https://github.com/PycKamil/skyfall/tree/0a81ba1096de849c6325734f5a9dd451b71a54a7).

This is an independent fork. The original [MIT license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md) are included. The interface examples use fictional content rendered locally.
