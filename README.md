# Skyfall

**Hands-free Mac control from the menu bar.** Start a session, ask for something, then pick up where you left off. Speech recognition, speaker matching and planning run on Apple silicon.

**[Download Skyfall for Apple silicon](https://github.com/Air-crypto/skyfall/releases/latest/download/Skyfall.dmg)** · [Release notes and checksums](https://github.com/Air-crypto/skyfall/releases/latest) · [Build from source](docs/build.md) · [Privacy](docs/privacy.md) · [Test results](docs/testing.md)

![Skyfall in the menu bar when paused and listening, with the floating controls during a task and after a reply](docs/images/skyfall.png)

Skyfall opens paused. Choose **Start Skyfall** in the menu bar for five minutes of hands-free use. By default, only a directed request from the enrolled speaker renews the timer. The overlay slips away between requests. **Stop Skyfall** switches off the microphone and releases the local engines.

## Install on macOS 27 or later

1. Download the disk image above. Open it, drag **Skyfall** into **Applications**, then eject the disk image. Launch Skyfall from Applications.
2. Review the model terms and download about 3.7 GB of core models. With Visual Answers enabled, the optional [3D models](docs/visuals.md) download automatically afterward (3.55 GB). You can turn this off during setup. Allow microphone input for speech, screen recording for screen context and Accessibility for actions.
3. Choose **Start Skyfall** in the menu bar, then **Voice profile… → Start enrollment**. Read the prompts and save your voice. Try **Test my voice** with actions disabled.

Try “Open my calendar.” If Skyfall misses your voice, open the menu before speaking again. After a close miss, choose **That was me…** within 90 seconds. Check the time and confirm on your Mac only if you were the sole speaker. Repeat your request after saving. The missed command never runs automatically. **Voice profile…** shows the latest result and lets you undo a variation or use **Improve match…** for a different microphone. [Troubleshooting](docs/build.md#troubleshooting) covers common causes.

If someone else gets through, try **Voice profile… → Stricter voice match**. It pauses learned variations and can miss short requests. Use **Test my voice** to try full sentences with actions disabled. Similar voices and recordings can still pass.

The app is self-signed and has no Apple notarization. macOS may block the first launch. Check the download against the release checksum and review [Apple’s advice on opening downloaded apps](https://support.apple.com/en-us/102445) before choosing whether to proceed.

**Updates** come from this repository. Skyfall checks daily while running, verifies the signed feed and disk image, and installs while paused or when you quit. Use **More → Check for Updates…** in the menu bar or change the defaults in **Settings → About**. Keeping the same app identity and location helps macOS retain permissions. Changing editions or signing certificates can require new grants.

## Keep talking while Skyfall works

Try “Could you pull up Wikipedia in Safari real quick?” or “Open Calendar, then open Calculator, then bring up Notes.”

You can also say “Open Brave,” pause for a second, then say “Now open YouTube.” Skyfall can carry the browser choice into the next complete website request when it verifies the same window. Naming a different browser in the second request takes precedence.

With the documents already open, try “Bring up the spreadsheet, then the PDF. What’s the invoice number?” A short pause after a switch can carry the verb forward to “and then the presentation.” A new voice check, the previous window and the order of the steps all have to agree. If you change windows yourself, name the next step in full.

If a step disappears after “then,” try the complete phrase, such as “then switch to the Calendar app.” A one-word destination may give Skyfall too little speech to distinguish you from somebody who joined the conversation.

In hands-free mode, Skyfall listens while acting. When two verified readings agree on a complete step, Skyfall can start an app, open a site or do a self-contained calculation while you continue. It runs one task at a time. Open **Up next** in the menu bar to see waiting tasks. Say “stop” or choose **Cancel Current Request** to cancel pending work. Earlier actions may already have happened.

Try “Open the timetable link and tell me when the ferry leaves on Friday.” With the page in front, Skyfall can follow a verified same-site link while you finish the question. You can say “Put that answer in a new TextEdit note” while it reads. The note waits for the answer and a fresh check of the source. “Go back to the original page” returns to the verified window.

For a recent form change, try “Actually, make that six instead” after entering a count, or “Never mind that last change” after checking a box. Skyfall checks the page, control and current value again. These corrections apply to the most recent supported change for up to 30 seconds. A stop cancels pending work and leaves completed actions in place.

If you turn to someone else, say their name first. Say “Skyfall” when you return to your request. Name detection is a heuristic. Overlapping voices may cause the entire request to be ignored. For a private conversation, pause from the menu bar.

If a request is unclear, local Gemma can take another pass at the wording. A proposed app or site must match your words and a destination Skyfall can verify. Give the full domain for an unfamiliar site. Your browser decides whether to reuse a tab. Form edits and sensitive actions still need a complete request.

For a browser task with several parts, try “Look up urban forestry on Wikipedia, then read the title and scroll down.” Skyfall can prepare a plan while you speak. A clear single action can take the fast path. For ambiguous wording or multiple steps, Gemma can generate an ordered list of operations. Skyfall checks the site, search terms and directions against your request, then checks the live tab before following up. Pages can take longer to load than the plan takes to make.

For a browser follow-up, try “Open YouTube in Brave.” Once the page is in front, say “Could you search for bicycle maintenance on there?” Then try “Actually, make that bicycle brakes.” Skyfall verifies the destination before reusing a search. Switching to a different site can break that connection.

Skyfall can switch to an already open app or an adjacent browser tab while you keep talking. Try “Open Calendar … actually, I meant Notes” or “Go to the previous tab … never mind.” With a recent switch, you can also correct yourself in the next breath. Skyfall has up to eight seconds from the switch to restore the original window or tab. Both sides must still match, and any mouse or keyboard activity can stop the reversal. A site may start playing media as soon as its tab becomes visible.

Launching a closed app, creating a tab, clicking a page control or submitting a form has no automatic undo. Skyfall never sends a generic Undo shortcut to cancel a switch.

## Visual answers

Start Skyfall, then speak or type. A small card in the upper-right corner follows
supported questions as they take shape. You can click through it to the app underneath.
Turn it off in **More → Visual Answers**. The picture can stay visible for
the duration of a request. It clears after completion, on pause or on lock.

| Try asking | What appears |
| --- | --- |
| “How far is Tokyo from Paris?” | A globe and approximate great-circle distance. Name one city to see it without sharing your location. |
| “What time is it in Tokyo?” | A live clock for the city’s time zone. The clock recognizes cities in the Mac’s time-zone list. |
| “Split $184 between four people with a 20% tip.” | $55.20 each, rounded to cents. The orange dots show the tip. |
| “Plot sine of x times cosine of y.” | A sampled surface. You can also type `plot sin(x) * cos(y)`. |
| “Draw a fox.” | A 3D point cloud with the optional local models, or a sketch from Gemma. |
| “Show me sunset orange, but darker.” | The color and its hex code. You can type a six-digit hex color too. |
| “Find the budget spreadsheet in Finder and open it in Numbers.” | An illustration of the handoff with live task status. |
| “Show me the team calendar and switch to week view.” | A diagram of the requested workflow. |
| “Look up a hummingbird hovering above an orchid.” | Both shapes can enter the same scene as you speak. |

For ordinary work, a separate local Gemma process describes the subject,
setting, moving part, movement and camera path. The card can start a
picture from a provisional noun while Gemma is still working. A correction
can stop a reconstruction in progress. Try “Find a sailing boat near a
lighthouse” or “Compare a road bike with a mountain bike.”

The [optional 3D pack](docs/visuals.md) is prepared automatically on Apple
silicon and adds about 1.77 GB on disk. Check progress or turn off the
download in **Settings → Models → Visual Answers**. Skyfall makes a small
view in memory, estimates its depth for an early preview, then reconstructs
a volume. The camera can sweep over the subject as the other sides arrive.
When the task shifts to a report, the same subject can settle into a page.
An illustration can misinterpret a request or invent details.

Without the pack, the local renderer still draws terrain, work surfaces and
data views. Gemma can add curves to the scene. Only bounded coordinates,
colors and motion descriptions are accepted. The renderer skips unusable
rows. It cannot open generated documents, scripts or URLs.

For a sketch, try “Animate a double helix slowly twisting.” Gemma writes math
for the number of strands, winding, radius, X, Y, Z, rotation and light.
The renderer checks the expressions and samples them within a shared budget
of 2,880 dots. It limits message length, numeric ranges, nesting and compute
cost. It never runs generated code. More complex ideas can look abstract,
and the picture can lose details. If generation fails the preview can remain.

Short follow-ups can build on the visible result. If you correct a
destination while speaking, the visualizer can withdraw its newest
details while retaining the previous scene. A short
burst of actions plays in order, with closely spaced steps compressed.
When the task runner reports a new activity for 650 ms, Skyfall can ask
Gemma for fresh detail. Revisiting a recent activity can restore the earlier
drawing. The picture settles between updates and each visual worker exits after
45 idle seconds. Skyfall needs events from its own task runner to follow
work inside another app or VM.

While you speak, partial transcripts can update the same picture. Ask
“How far is it from Tokyo to Paris?” and the globe appears, marks Tokyo,
then turns and draws the route when it hears Paris. If speech recognition
delivers the whole question at once, Skyfall plays the stages in order.
The same approach adds layers to sketches, adjusts shares and tips, and
updates a workflow preview as you add steps. Only real task events set the
active app and progress. Previews cannot run commands.
For an ambiguous city, Skyfall can use the other endpoint's country when
there is just one matching city there. It shows the country it inferred.
Include the state or region to specify another location.
With macOS Reduce Motion on, the dots go straight to their final positions.
Common calculations and clocks use their original local data directly.

Generated illustrations can simplify or misinterpret a request. The status line
and progress indicator come from actual app events. Only the main assistant
can take actions. The director can receive short filtered prompts, scene summaries and activity
cues over a private pipe, plus the previous prompt for relevant follow-ups
within 90 seconds. The reconstruction worker receives short subject phrases.
Neither receives screen contents, microphone audio, clipboard or app replies.
Some private requests show status alone. The helpers warm up when Skyfall
starts listening with Visual Answers enabled. They share system resources
with the main assistant and exit on pause or when Visual Answers is disabled.

### Long tasks

The microphone still closes at the five-minute listening deadline. An
accepted request that is still running gets four minutes to finish. Verified
changes during that request renew this finishing window. Waiting for approval,
a pause, completion or four minutes without verified progress ends unattended
execution. Generated pictures and screen notifications cannot extend the
deadline. The safety checks apply throughout, even with visuals turned off.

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

- **Speaker verification** is on by default. Three samples build a voice profile and a fourth phrase checks the match. To change this setting, stop Skyfall and choose **More → Speaker Verification**. With verification off, any nearby speaker or recording can issue commands while Skyfall is listening. Your profile stays on this Mac for when you turn verification back on.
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
| Browser logic | 710 / 710 assertions | Navigation rules and table reasoning on fixtures |
| Speaker comparison | 6 / 7 same-speaker matches · 0 / 14 other-speaker matches | Small public audio set |
| Idle pause | 300.04 s / 300.08 s | After Start / after a simulated verified request |

These are regression checks. They do not estimate success rates on arbitrary websites, real conversations or unfamiliar speakers. The [test guide](docs/testing.md) includes commands, limitations and the missed voice comparison.

## Credits

Built on **[Skyfall by Kamil Pyć and contributors](https://github.com/PycKamil/skyfall)**. Their work on the native Mac app, on-device Gemma model, voice stack and computer control made this fork possible. The starting point was [v0.3.1 at `0a81ba1`](https://github.com/PycKamil/skyfall/tree/0a81ba1096de849c6325734f5a9dd451b71a54a7).

This is an independent fork. The original [MIT license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md) are included. The interface examples use fictional content rendered locally.
