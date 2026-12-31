# Privacy and controls

Skyfall is a local assistant with extensive access when you allow it to control the Mac. Treat the app, its model files and the software used to build it as trusted code. A checksum identifies a file. It cannot guarantee that the file is safe.

## When the microphone runs

- **Paused on launch.** A regular launch starts the menu item without starting the speech or planning engines. Completing first-run setup may require separate permission prompts.
- **Start Skyfall.** The five-minute window begins. The orb appears briefly and then tucks away. The menu shows the remaining time. You can bring the orb back with **More → Show Skyfall**.
- **Speaker verification.** Matching is on by default. Stop Skyfall, then choose **More → Speaker Verification** to change it. When off, any nearby speaker or recording can make requests, use available conversation context and reset the five-minute timer. The menu shows “Any voice”. This setting skips identity checks and learning. Your saved voice profile stays on this Mac for when you turn matching back on.
- **With verification on.** Voice activity runs locally. The speaker check examines each audio span before Parakeet transcribes it, including overlapping windows of longer speech. Hands-free mode can process verified portions while you are speaking. A match alone cannot keep the session open.
- **While listening.** When listening starts, Skyfall can warm the local planner with a fixed example. With verification on, the local recognizer can prepare text after a preliminary match while the full speaker checks finish. A changed recording, profile or request invalidates the corresponding preparation. In this mode Skyfall verifies the final segment separately. Preparing an intent cannot read the screen, perform a browser action or extend the listening window.
- **Planning in the browser.** The local browser planner receives the request text, a supported site name when available and whether there was a recent search. It receives no page contents, URLs from browser history, voice profile or screen images. The model chooses operations. Skyfall binds destinations and search terms to your words and checks the actual browser before acting. A website still receives normal network requests when you visit or search it. A cancellation can stop pending actions. It cannot recall a request already sent.
- **Capturing speech.** The microphone passes short blocks of samples to the local recognizer. If the audio device changes or drops samples, Skyfall abandons the interrupted speech. Pause briefly before repeating the whole request. On supported Macs, progress checks can use Core ML for voice comparisons and Metal for word timing, including on battery. The CPU handles the final transcript and, when enabled, the full speaker check.
- **Following several instructions.** With verification on, Skyfall uses local word timestamps to check for a speaker change between steps. For “Open Calendar, then Maps,” it checks the voice at the end of the second step as well as the entire utterance. Short names, a change in background noise or a misplaced word boundary can make it stop. A completed step can remain in effect. Check the current window before repeating only the missing step.
- **Switching windows.** If your settings allow it, Skyfall can bring an already open, single-window app forward while you finish speaking. You may see a brief switch while you qualify or change your request. A correction can restore the previous window for up to eight seconds when both windows still match and there has been no intervening input. When you say “actually, I meant …”, the replacement must resolve to a different explicit target. A separate correction requires a recent switch in the same listening session. Switching windows cannot reverse typing, opening a URL or sending anything. A noisy room, a different voice or a late correction can prevent a rollback.
- **Talking to someone else.** To resume after a side conversation, say “Skyfall” and name the next app. The listener can misinterpret who you are addressing. Pause Skyfall from the menu bar when you want private conversation or need to prevent any switches.
- **Switching tabs.** A verified request for an adjacent tab can select it while you are still speaking. For up to eight seconds, a correction can switch back if the original tab strip and window are unchanged and you haven't taken control. An opposite direction is relative to the original selection. Switching back leaves any activity triggered by showing the tab in place. A new tab, a search and a form submission cannot use this preview.
- **Reading a window.** An explicit question about a visible field or total can start local text recognition during the pause. This requires an allowed foreground window, matching speech readings and a strong voice match. Skyfall compares two captures of that window at different resolutions. It discards an unfinished read when speech resumes or the window changes. Reusing the answer requires a fresh match of the question, voice profile, input session and window. The captures are transient. The question and answer are subject to the usual history settings.
- **While tasks are running.** The in-memory queue holds at most 32 KiB of pending text, with up to 4 KiB per task. Independent items expire after 90 seconds. Steps that rely on a previous action or launch expire after 15 seconds. Every step goes through the usual permission checks. Use **Cancel Current Request** if a spoken stop is too short to verify.
- **Timeout.** The microphone closes after five minutes without a request. An approved task can continue with the mic off while verified progress renews a four-minute deadline. Waiting for a confirmation, pausing or running out of time ends unattended work. Lock and sleep pause the session. A picture changing never counts as progress.
- **Stop Skyfall.** Stops listening, cancels the current request and releases the local engines. **Cancel Current Request** stops just that request. Hiding the orb leaves an active session running.

The [speaker check](../Sources/SkyfallSession/OwnerVoice.swift), [intent rules](../Sources/SkyfallSession/OwnerRequest.swift) and [timer](../Sources/SkyfallApp/ListeningWindow.swift) are separate. The timer counts from the accepted utterance, even if the answer takes time. Keyboard input and assistant replies leave the deadline unchanged. The [intent retry](../Sources/SkyfallSession/LocalInterpretation.swift) gives local Gemma the current request. Generated text cannot supply a new domain, a keystroke or a permission grant.

A voiceprint can match the wrong person, reject a short command or match a recording. In longer requests Skyfall also compares short stretches in the middle with the speech on either side. This can catch some speaker changes. A similar voice, a brief interruption or overlapping speech can still pass. An enrolled speaker giving a direct instruction to someone else can extend the timer. Keep macOS security controls and action confirmations enabled for sensitive work.

## Correcting a missed voice check

When a clean sample comes close to the enrolled voice, **That was me…** appears in the menu and the voice profile. Check the time and duration. Confirm on this Mac only if you were speaking alone. The offer holds one numerical sample in memory for up to 90 seconds. A new completed voice check, dismissal, stopping the session or a profile change invalidates it. The rejected utterance cannot be replayed as a command. Repeat the request after saving.

Skyfall keeps at most six approved variations. Each must stay close to the original enrollment. A variation can help with a full utterance after the original check misses. It cannot authorize a speculative switch, override conflicting speech in parts of the recording or extend listening on its own. Very short, inconsistent or distant samples may have no offer. Open **Voice profile… → Undo last…** to remove a variation or **Clear all…** to keep only your enrollment and microphone adjustment. If you need a different microphone, use **Improve match…**.

## If a similar voice gets through

**Voice profile… → Stricter voice match** is off by default. It raises the required similarity to the enrolled voice for both live and completed speech. It also tightens the extra check before switching apps. You may need a longer phrase. Saved variations stay on disk, and Skyfall pauses their use and collection. Changing the setting in either direction requires Mac authentication. A pending correction expires when you change the setting.

Try **Test my voice** with your usual microphone and the people around you. A stronger check can still make mistakes. For sensitive work, pause listening from the menu bar.

## What stays on the Mac

The app keeps its internal identifier and legacy support folder names so local updates can reuse the existing profile, settings and models.

| Item | Location under `~/Library/Application Support/` | Retention |
| --- | --- | --- |
| Speaker profile | `Skyfall Personal/owner.json` | Numerical reference and model identifier until removal. Enrollment audio is discarded. The reference is sensitive biometric data. |
| Approved voice variations | `Skyfall Personal/owner.variations.json` | Up to six numerical references tied to the enrollment, stored locally until removed. Treat these as sensitive biometric data. |
| Optional microphone adjustment | `Skyfall Personal/owner.adjustment.json` | One local numerical reference linked to the original enrollment. Replaced when you save another adjustment and deleted with the profile. |
| Stricter matching preference | `Skyfall Personal/owner.strict` | Empty marker while enabled. Removed when you turn it off or delete the profile. |
| Conversation memory | `Skyfall Personal/Conversations-v1.sealed` | Up to 120 eligible exchanges, each available for up to two hours. |
| Action history | `Skyfall/action-log.jsonl` | Controlled separately by history settings. Check the retention period or turn saving off. |
| Drafts | `Skyfall Personal/Local Drafts/` | Ordinary files until removed. Use **Show Local Drafts** to find them. |
| Core and optional models | `Skyfall/models/` and `Skyfall Personal/models/` | Installed independently of the session. Stop releases loaded engines while keeping the files on disk. |

The [recent journal](../Sources/SkyfallSession/RecentMemory.swift) uses AES-GCM with a local Keychain key and binds the store to the voice profile. It can store short questions, answers, source labels and limited structured context. The app excludes expired entries when reading and prunes the file while running and unlocked. The time limit governs recall. A sleeping or closed app cannot physically delete data at an exact deadline.

Use **History & drafts → Remember for Two Hours** to control future recall. Turning it off clears the journal. **History & drafts → Clear Conversations** clears the journal without deleting drafts or the action log. Removing a profile also clears recent memory and requires Mac authentication. The sensitive-text filters can miss private material. Action history is a separate readable local log that may include request text, target names and results. Review both controls before sharing a Mac.

## Visual Answers

The picture is a separate local process pipeline. Skyfall can send short
transcript fragments, recent related requests and checked activity hints
to its local Gemma helper. Subject phrases can go to a second helper if the
[optional 3D pack](visuals.md) is present. Both use private pipes. The
visualizer does not receive microphone samples, screenshots, pasted content,
page contents, voice embeddings or the action model's replies. Its filters
skip likely secrets and dictation. Ordinary speech can still be personal.

Generated views, masks and points stay in process memory. Skyfall can retain
the visible picture, a small return cache of completed shapes and the last
eligible prompt for a follow-up. It clears the visible task on cancellation,
pause or lock. Visual prompts and generated pictures have no separate disk
history. The main assistant's conversation and action history settings still
apply. Use **More → Visual Answers** to turn off the feature.

## What can leave the Mac

With Visual Answers on, Skyfall automatically fetches [3D model files](visuals.md)
from Hugging Face after core setup or on first Start after an update. The
servers receive ordinary download requests, including your IP address and
requested file ranges. These requests contain no prompts, speech or screen
content. Turn off **Automatically download 3D visuals** during setup or in
**Settings → Models**. A download already in progress can continue when the
microphone pauses. You can also prepare the pack from offline inputs.

Build and onboarding fetch the files identified in [the notices](../THIRD_PARTY_NOTICES.md). Local inference does not require a hosted model API. A website you visit, a web search you request, or an app you control can still transfer data according to its own settings. Files can also be included in local backups.

The downloadable app checks [this fork’s release feed](https://github.com/Air-crypto/skyfall/releases/latest/download/appcast.xml) daily through Sparkle, even while paused. GitHub and its download servers can see ordinary request details such as IP address and application version. System profiling is off. Voice samples, enrollment, conversations, screen content and file contents stay out of update requests.

In **Settings → About**, turn off automatic downloads to review updates yourself, or turn off daily checks to prevent scheduled update requests. The menu still offers **More → Check for Updates…**. Source builds made with `make app` or `make app-reader` omit the updater.

The shipping configuration rejects the command-line request relay, diagnostic screen dumps, fixture actions and event logging flags. The read-only permission preflight is retained. Optional coding-agent controls are separate from spoken commands. Leave them disabled unless you have reviewed their scope.

## When Skyfall pauses or asks

A current selection can resolve “open it.” A memory from a previous session cannot by itself grant access or identify a live UI object. Keep the original window visible. A changed target, security dialog or intervening input can pause the workflow. Earlier steps may already have taken effect. Check the visible result before resuming.

| Target changed | Confirmation requested |
| --- | --- |
| ![Paused card asking the user to return to Finder](images/paused.png) | ![Confirmation card for opening TextEdit](images/confirm.png) |

A completed reply appears in a separate bubble. Click it to dismiss it.

<img src="images/answer.png" width="484" alt="An example reply about a meeting time and a floor plan">

All three examples use synthetic interface state. Never include personal screenshots, profiles, transcripts, credentials or action logs in a public bug report.
