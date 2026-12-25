# Privacy and controls

Skyfall is a local assistant with extensive access when you allow it to control the Mac. Treat the app, its model files and the software used to build it as trusted code. A checksum identifies a file. It cannot guarantee that the file is safe.

## When the microphone runs

- **Paused on launch.** A regular launch starts the menu item without starting the speech or planning engines. Completing first-run setup may require separate permission prompts.
- **Start Skyfall.** The five-minute window begins. The orb appears briefly and then tucks away. The menu shows the remaining time. You can bring the orb back with **Show Skyfall**.
- **While active.** Voice activity runs locally. The speaker check examines each audio span before Parakeet transcribes it, including overlapping windows of longer speech. Hands-free mode can process verified portions while you are speaking. A match alone cannot keep the session open.
- **While tasks are running.** Up to eight independent requests wait in memory for at most 90 seconds. The menu can show these requests. Each runs through the usual permission checks. An early launch can happen before you finish a correction. A revised transcript can stop the remaining steps but cannot undo an action already performed. Use **Cancel Current Request** if a spoken stop is too short to verify.
- **Timeout.** Input stops. A request already in progress may finish with the microphone off, subject to a four-minute limit. A pending confirmation cannot keep listening alive. Lock and sleep pause the session.
- **Stop Skyfall.** Stops listening, cancels the current request and releases the local engines. **Cancel Current Request** stops just that request. Hiding the orb leaves an active session running.

The [speaker check](../Sources/SkyfallSession/OwnerVoice.swift), [intent rules](../Sources/SkyfallSession/OwnerRequest.swift) and [timer](../Sources/SkyfallApp/ListeningWindow.swift) are separate. The timer counts from the accepted utterance, even if the answer takes time. Keyboard input and assistant replies leave the deadline unchanged. The [intent retry](../Sources/SkyfallSession/LocalInterpretation.swift) gives local Gemma the current request. Generated text cannot supply a new domain, a keystroke or a permission grant.

A voiceprint can match the wrong person, reject a short command or match a recording. An enrolled speaker giving a direct instruction to someone else can extend the timer. The profile helps filter unwanted speech. Keep macOS security controls and action confirmations enabled for sensitive work.

## What stays on the Mac

The app keeps its internal identifier and legacy support folder names so local updates can reuse the existing profile, settings and models.

| Item | Location under `~/Library/Application Support/` | Retention |
| --- | --- | --- |
| Speaker profile | `Skyfall Personal/owner.json` | Numerical reference and model identifier until removal. Enrollment audio is discarded. The reference is sensitive biometric data. |
| Optional microphone adjustment | `Skyfall Personal/owner.adjustment.json` | One local numerical reference linked to the original enrollment. Replaced when you save another adjustment and deleted with the profile. |
| Conversation memory | `Skyfall Personal/Conversations-v1.sealed` | Up to 120 eligible exchanges, each available for up to two hours. |
| Action history | `Skyfall/action-log.jsonl` | Controlled separately by history settings. Check the retention period or turn saving off. |
| Drafts | `Skyfall Personal/Local Drafts/` | Ordinary files until removed. Use **Show Local Drafts** to find them. |
| Core and optional models | `Skyfall/models/` and `Skyfall Personal/models/` | Installed independently of the session. Stop releases loaded engines while keeping the files on disk. |

The [recent journal](../Sources/SkyfallSession/RecentMemory.swift) uses AES-GCM with a local Keychain key and binds the store to the voice profile. It can store short questions, answers, source labels and limited structured context. The app excludes expired entries when reading and prunes the file while running and unlocked. The time limit governs recall. A sleeping or closed app cannot physically delete data at an exact deadline.

Use **Remember for Two Hours** to control future recall. Turning it off clears the journal. **Clear Conversations** clears the journal without deleting drafts or the action log. Removing a profile also clears recent memory and requires Mac authentication. The sensitive-text filters can miss private material. Action history is a separate readable local log that may include request text, target names and results. Review both controls before sharing a Mac.

## What can leave the Mac

Build and onboarding fetch the files identified in [the notices](../THIRD_PARTY_NOTICES.md). Local inference does not require a hosted model API. A website you visit, a web search you request, or an app you control can still transfer data according to its own settings. Files can also be included in local backups.

The downloadable app checks [this fork’s release feed](https://github.com/Air-crypto/skyfall/releases/latest/download/appcast.xml) daily through Sparkle, even while paused. GitHub and its download servers can see ordinary request details such as IP address and application version. System profiling is off. Voice samples, enrollment, conversations, screen content and file contents stay out of update requests.

In **Settings → About**, turn off automatic downloads to review updates yourself, or turn off daily checks to prevent scheduled update requests. The menu bar still offers a manual check. Source builds made with `make app` or `make app-reader` omit the updater.

The shipping configuration rejects the command-line request relay, diagnostic screen dumps, fixture actions and event logging flags. The read-only permission preflight is retained. Optional coding-agent controls are separate from spoken commands. Leave them disabled unless you have reviewed their scope.

## When Skyfall pauses or asks

A current selection can resolve “open it.” A memory from a previous session cannot by itself grant access or identify a live UI object. Keep the original window visible. A changed target, security dialog or intervening input can pause the workflow. Earlier steps may already have taken effect. Check the visible result before resuming.

| Target changed | Confirmation requested |
| --- | --- |
| ![Paused card asking the user to return to Finder](images/paused.png) | ![Confirmation card for opening TextEdit](images/confirm.png) |

A completed reply appears in a separate bubble. Click it to dismiss it.

<img src="images/answer.png" width="484" alt="An example reply about a meeting time and a floor plan">

All three examples use synthetic interface state. Never include personal screenshots, profiles, transcripts, credentials or action logs in a public bug report.
