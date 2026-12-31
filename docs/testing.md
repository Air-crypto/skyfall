# Testing Skyfall

The [release checks](build.md#maintainer-checklist) cover the signed update path separately. Local test builds do not check GitHub for new versions.

These measurements come from a local regression run on Apple silicon with macOS 27. They exercise code paths and known examples. A passing test can mean the assistant safely declined an action. None of the figures below measures broad task success, battery life or live microphone accuracy.

## Reproduce the checks

### Replay fresh recordings

Use `python3 -B Tools/check.py VoiceTimingCheck /absolute/path/to/manifest.json` after installing the local speech models. This optional check feeds WAV files at real-time speed through speaker verification, speech recognition and the request queue. It creates a temporary test profile from three recordings of one speaker. It never starts a microphone or an app controller. It deletes the test profile on exit. Use recordings you have permission to process and keep them outside this repository.

Each case supplies the time of the last relevant sound in the original recording in milliseconds. Include any leading quiet in that time. Use an audio editor to mark it independently of the speech detector. The driver feeds the entire file, including any words after the marker. Paths are relative to the manifest. A packet of 160 samples represents 10 ms at the input to the recognizer.

```json
{
  "references": ["one.wav", "two.wav", "three.wav"],
  "cases": [
    {"wav": "request.wav", "cueMs": 1570, "packetSamples": 160, "expected": ["Open Calendar"]},
    {"wav": "sequence.wav", "cueMs": 3160, "stepEndsMs": [1150, 3160], "packetSamples": 160,
     "expected": ["Open Calendar", "Switch to Dictionary"]},
    {"wav": "other-speaker.wav", "cueMs": 1680, "packetSamples": 320, "expected": []}
  ]
}
```

The check emits JSON for each case in order, without printing the speech or voiceprint. Inspect `matches` on every row, including rows with no deliveries. The comparison ignores punctuation and letter case but keeps words, order and numbers. An empty expected list means no text should reach the handler. A nonempty list specifies each handoff separately. The command can run successfully even if a case mismatches.

* `ms` measures the time from the marker to a handoff. Negative values can occur when Skyfall recognizes a complete step during a longer request.
* For a sequence, provide optional `stepEndsMs` with one increasing timestamp per expected handoff, ending at `cueMs`. When every handoff matches in order, `perStepMs` reports each delay from its own last relevant sound. A missed, changed or extra step leaves this field absent. Include these cases in your failure count.
* `endpointMs` measures the detector's decision relative to the marker, when available. `reused` indicates that a prepared transcript matched the final recording.
* `feedLatenessMs` is the largest scheduling delay while delivering the input packets. Keep high values visible when comparing runs.

Measure the first visible change and the completed task separately on a live desktop. A handoff alone cannot establish that the action was correct or visible. Report the number of missed requests, extra handoffs and unexpected acceptances alongside the timing distribution. Test different speakers, microphones, room sounds, pauses and corrections. Keep a separate set of speakers and phrasings for evaluation after tuning.

### Checking recognition on Apple silicon

The menu bar app uses a 348 ms threshold on the main speech detector. The detector works in 32 ms frames and can place a boundary after the last audible word. A second detector nominates a possible ending much sooner. Skyfall uses this time to check the speaker, transcribe, score intent and prepare some read-only answers. A new syllable can invalidate the work. Two matching transcriptions of a complete request can trigger a reversible window or adjacent tab switch while speech continues. Ambiguous navigation keeps the acoustic pause. The final recording still controls corrections and cancellation.

On eligible Macs, the preview recognizer uses Metal with the pinned Parakeet weights, half-precision activations and single-precision sums. Final recognition still uses the CPU. To compare the two on a set of short mono 16 kHz WAVs, run the optional hardware check from the project root with absolute paths.

```sh
python3 -B Tools/check.py AcousticCheck --parakeet \
  "/absolute/path/to/voice/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8" \
  "/absolute/path/to/request.wav" "/absolute/path/to/another.wav"
```

This checks repeatability in reverse order and compares the text and token timings of two preview decodes. A disagreement can move a phrase boundary even when the words match. For an accuracy check, compare each transcript with a separately prepared reference. Keep recordings and profiles outside the repository.

### Local intent scoring

With the local Gemma model installed, run `python3 -B Tools/check.py DirectIntentCheck --check-order` to evaluate a cached prompt and fixed vocabulary. The optional second pass reverses the scoring API's token order and compares scores by meaning. Its time is excluded from the reported latency. The benchmark does not post actions, sample the microphone or capture windows.

The [scoring examples](../Tests/Scoring) distinguish launching an app, visiting a site, searching for a query, withdrawing an instruction and everything outside this single-step task. A bare search provider counts as a site. The last class includes both conversation and legitimate requests that require a different planner. A class alone never grants permission to act. The combined experiment uses local evidence when available, then requires a gap of more than 1.5 between the best and second-best log scores. The raw model and checks-only baselines use the same phrases.

Use the 168 development cases for iteration. The 100 reserved cases and 80 informal follow-up cases have now been evaluated. Bring new examples before making another claim about unseen requests. The follow-up also measures a veto that can withhold a proposal without substituting a different action. It leaves an explicit retraction intact. Results can depend on installed apps. The scoring and combined timings exclude model startup, speech recognition, identity checks and app response.

To compare with the earlier dynamic list, run `python3 -B Tools/check.py IntentScoringCheck`. This older check reverses the vocabulary inside the instructions. DirectIntentCheck keeps the instructions unchanged and reverses only the scoring API token array. That isolates order dependence from prompt changes.

### Local browser plans

`python3 -B Tools/check.py BrowserPlanCheck` uses a deterministic model double to check scoring, fallback, binding, queue ownership, stale contexts, corrections, untrusted output and incomplete requests. It runs as part of `make test`.

After installing the local Gemma model, run `python3 -B Tools/check.py BrowserPlanCheck --gemma` for a separate smoke test. It runs single and compound examples with the real model and reports the number of scored and generated plans plus individual warm planning times. This check never starts a microphone or a browser. Treat its examples as development inputs.

The browser path tries a complete literal action first. For an eligible single operation, Gemma scores fixed action names. A score below 0.90, an unsupported scoring call or a choice that cannot be bound triggers full plan generation. A multi-operation request can go directly to generation. A generated plan must cover the request in order. Every argument comes from the user's words or a verified site reference. A follow-up queued behind a visit must still match that visit, browser and tab.

For a voice benchmark, mark the end of the relevant speech independently of the detector. Record when the bound plan is ready, when the browser receives the first action and when the requested result is visible. Count timeouts, incomplete plans, wrong targets and withheld requests as failures. Report controls separately, including speaker changes, conversation, corrections and withdrawals. An ideal page context, a typed prompt or a headless browser tests only part of the live path.

### Named controls in one window

Run `python3 -B Tools/check.py ControlPathCheck` for deterministic checks of ordered navigation, ambiguous or renamed controls, cancellation, stale progress, invalid model output, low scores and position bias. This check uses an in-process model double. It never activates a window.

For multi-step navigation, the ordinary launch, website and document safety rules still apply. Before treating a request as a question or an unresolved launch, Skyfall can bind it to an ordered list of named controls in one app. Gemma scores an explicit list against the request. Only a normalized match score of at least 0.999 and a unique exact control label can take the direct path. Ellipsis, a weaker score or unavailable scoring triggers full generation. Every generated label must match its part of the original request. For an implied verb, Gemma can corroborate its complete extraction in a separate scoring pass. This saves the two screen scores only when that pass also reaches 0.999 and the spoken, generated and displayed labels match exactly. The position of each label comes from the words of the request. Even a confident classification cannot establish order. For a fully explicit instruction with just one optional UI role word, Skyfall can also score a second version omitting that word. Both versions must reach 0.999. The shorter name still needs a unique live control and no competing control with the same name and a different role. When these checks cannot corroborate an extraction, the screen scorer must select the same target in both display orders at a score of at least 0.90.

While listening, Skyfall can prepare this interpretation on the last stable words. When a phrase can describe either a browser task or an in-app sequence and the website proposal fails, the same local worker can continue to the control planner. The browser decline is cached only for the matching site and wording. No screen or accessibility target travels with that preview. A different transcript, speaker revision, session or final request discards it. The live executor checks the same window and control again, uses the accessibility press action and looks for changed controls before continuing. A missing control, secure field, modal prompt or ambiguous target stops that plan. No generated label can supply a URL, a key, text to enter or an instruction to another application.

For verified speech only, the recognizer may have joined two complete words that are separated on screen. A single space may be restored between words of at least three letters, with all ASCII letters identical. The split must be unique, pass the safety checks, avoid other app and website names and get two matching scores against the original spoken word with the controls in opposite orders. Typed text gets no spacing correction. A missing starting control cannot be replaced with a guessed click.

Test this route through `RealSession` with a screen probe and an event poster that records actions. A response marked completed can be an explanation or a refusal. Require the exact ordered actions, a verified change after every step, no extra input and the final success state. Include rejected speech in the denominator. Report time from the end of speech separately from time after transcript delivery. In-process clicks do not measure the macOS accessibility service or another application's response.

### Regression suite

Use a visible checkout in a local folder. Run the commands from its root. The [build guide](build.md) lists the prerequisites. The first run needs network access for the pinned runtime, speaker model and test audio. No private voice profile is required.

```sh
make app
make test
make preview
make replay
```

| Command | Result | What it exercises |
| --- | --- | --- |
| `make test` | 32 Swift test executables passed | Request handling, arithmetic, documents, workflow guards, memory, browser logic, session state, speaker comparisons, visuals and 3D model setup |
| `make test` | 159 fixture files verified, four loopback sites checked | SHA-256 manifests, expected page bytes, host and path checks, content policy |
| `make test` | 415 interface and power checks passed | Start, stop, deadlines, repeated sessions, menu state, visual sequences and a simulated finishing request |
| `make preview` | 627 overlay assertions passed | AppKit and SwiftUI geometry, confirmation buttons, status and answer presentation |
| `make replay` | 448 of 448 requests across 160 of 160 sequences | Fixed-seed tables, schedules, inventory, invoice math, corrections and follow-up state |

[FixtureCheck.py](../Tests/FixtureCheck.py) starts each example server on loopback and closes it before starting the next one. It exercises HTTP behavior. Browser navigation, accessibility and real UI control require separate interactive checks. [Try the workflows](../Examples/README.md) with fictional data in a normal desktop session.

The standard visual pack checks run offline. To test the full conversion and
reuse path, run `python3 -B Tools/check.py VisualPackCheck --install`. This
downloads up to 3.55 GB to `.build/visual-pack-test`. Allow 5.9 GB free.
The integration test leaves the verified pack there for local testing.
No files are installed into Application Support.

### Selected checks inside the suite

Counts can vary with the installed applications and browsers. The session suite separately checks direct dispatch of a literal app request, model scoring and fallback for indirect wording, and a conflicting Finder item in both cases.

| Source | Result | Scope |
| --- | --- | --- |
| [IntentCheck](../Tests/IntentCheck.swift) | 72 background, 56 direct, 10 contextual examples, zero mismatches | Language rules on supplied text |
| [GuardCheck](../Tests/GuardCheck.swift) | 5,656 / 5,656 | App and browser targets, transcript stability, speaker boundaries, model proposals, queue limits and cancellation |
| [VisualCheck](../Tests/VisualCheck.swift) and [PointGeometryCheck](../Tests/PointGeometryCheck.swift) | 202 and 22 checks passed | Visual answers and point geometry. These checks do not measure how recognizable a generated object is. |
| [SessionCheck](../Tests/SessionCheck.swift) | 204 / 204 | Simulated app and URL dispatch, reversible switches, corrections, speaker settings, conversational requests, intent retries, queued tasks, interruptions and ambiguous Finder names |
| [BrowserPlanCheck](../Tests/BrowserPlanCheck.swift) | 186 / 186, or 195 / 195 with the separate local Gemma check | Scoring, full generation, binding, cancellations and stale context |
| [ControlPathCheck](../Tests/ControlPathCheck.swift) | 331 / 331 | Named steps, changed controls, ambiguous labels and incomplete sequences |
| [RefinementCheck](../Tests/RefinementCheck.swift) | 421 / 421 | Follow-up edits to earlier answers |
| [MemoryCheck](../Tests/MemoryCheck.swift) | 567 assertions | Recall, filtering, validation and expiry cases |
| [ArchiveCheck](../Tests/ArchiveCheck.swift) | 5 isolated process starts | Synthetic encrypted exchanges, restart, pruning and expiry |
| [PageCheck](../Tests/PageCheck.swift) and [BrowserDataCheck](../Tests/BrowserDataCheck.swift) | 132 and 578 assertions | Page navigation rules and data reasoning |
| [IntegratedCheck](../Tests/IntegratedCheck.swift) | 519 / 519 | Combined workflow behavior on fixtures |

You can run a single executable with `python3 Tools/check.py GuardCheck`. The dashboard counts are overlapping views of this suite. They should not be summed into a total number of distinct tasks.

## Continuous speech and intent checks

On a change of addressee, test both a genuine return and a second speaker supplying the entire ending or only the words after the assistant’s name. Include a sentence break and a comma in the transcript. A local title question needs a real acoustic break and an independently verified request. Neither a punctuation mark nor a successful earlier match can authorize a new action.

The speech checks use temporary profiles and local input files. No live mic or desktop is needed. The guard tests cover corrections that keep the original browser and search provider, named asides, spoken vetoes, and the quiet boundary before a reversible switch. The session checks inject app launch, URL, input and screen handlers. They also force the model to propose a launch for a visibility question, which the session must refuse.

Check speech continuity with a lost audio packet, an overrun, a change of device and a reset during a speaker check. A spoken suffix must never become a separate request after a gap. For app corrections, test both a successful return to the original window and an interrupted one. Changing the front window or typing during the return should block a replacement, including when the final transcript arrives.

In timing experiments, record the last foreground speech sample, the first reversible preview, the confirmed end of the segment, final verification and recognition, and the first observed change in the target app. A preview may precede the end of a multi-step utterance. A simulated handler can measure dispatch time only. Measuring a visible result requires a separate run on a real desktop.

For reversals, record each attempted destination and the final window or tab. Count any wrong intermediate switch even if the last step restores it. Include a separate correction after a pause and a run where the user changes focus. A stale receipt must leave the user's selection alone. A test with no preview callbacks can measure final dispatch only.

For each clause, report the elapsed time from its own last spoken sample as well as the end of the entire recording. Keep early results signed. Record incorrect previews, successful rollbacks, missed requests and wrong final actions separately. For web tests, distinguish sending the URL from observing a matching title and document URL. Neither observation establishes that a site finished rendering.

Use a temporary speaker profile and a separate, disposable browser profile for live tests. Start with no test documents open. Restrict the test handler to the selected apps and public queries. Stop on user input, a permission prompt or a change to an unrelated window. Verify that all test processes have exited before removing the temporary profile. Never ship the test handler or replace the user's voice profile.

### Previous local exercises

A separate local exercise fed a 22.8-second synthetic English recording in 100 ms chunks to a temporary speaker profile, Parakeet and the session driver. The test intercepted app launches and URLs in memory. All 14 steps in the sequence reached the simulated handlers in order, including nine while the recording was still playing. The first step arrived after 4.0 seconds of audio. An adjacent duplicate app launch was coalesced. Real microphones, speech patterns, app load times and accessible controls can change those results.

Seven conversational requests with the installed local Gemma model and simulated app and URL handlers reached the expected targets. Some used the fast route. These examples assess the combined system on a small set of phrases. They do not measure the model in isolation. The automated checks above use fixtures for model output and include rejection of invented destinations.

## Speaker comparison

Test a complete utterance and its parts separately. [SpokenSections](../Sources/SkyfallSession/SpokenSections.swift) uses recognizer timing to locate transitions. [OwnerVoice](../Sources/SkyfallSession/OwnerVoice.swift) checks the original enrollment, adjacent clauses and the words at a new destination. Include a second speaker after a conjunction and in the middle of a three-part instruction. Repeat with different audio offsets. Check the early preview log as well as the final request. A restored window still counts as a switch. An unresolved second speaker’s request that reaches the planner counts as a failure even if it never launches anything.

[The voice check](../Tests/Test.swift) builds temporary profiles for three speakers using seven public reference clips. It compares every profile against seven public test clips from [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models). Files are verified against [assets.json](../config/assets.json).

| Comparison | Accepted | Rejected |
| --- | ---: | ---: |
| Same speaker | 6 | 1 |
| Different speaker | 0 | 14 |

The missed same-speaker example matters. Very short requests and microphone changes can cause rejection. These comparisons reuse speakers and clips. They are too few to predict real-world error rates or resistance to replay.

Test **Stricter voice match** separately with similar voices. The checks construct a temporary reference that falls between the standard and stricter cutoffs. They cover early switches, preparation, completed commands, saved examples, stale requests, restart, deletion and switching back. Also use short phrases in both modes to measure how many genuine commands are lost. A small or synthetic speaker set cannot establish that only the enrolled person can issue commands.

The microphone adjustment tests use a temporary profile. They check that cancellation and stale audio cannot save changes, that a fourth sample must match, that saving leaves the original profile byte-for-byte intact, and that removing the profile also removes the adjustment. They do not measure how much an adjustment will help a particular speaker.

For **That was me…**, check the timestamp before confirming a recent miss. The tests exercise a single pending sample, its 90-second expiry, invalidation by a newer check, the six-variation limit and rollback. A variation must match the original enrollment closely enough. Confirming it does not replay the missed instruction. Test with a second speaker and overlapping speech before interpreting any improvement as a lower error rate.

After Parakeet is installed, `make test-voice` also passes prerecorded audio through the voice pipeline. The run produced no partial or final transcripts for the nonmatching test segments. The voice checks never open a microphone. The opt-in app control **Test my voice** is the place to check an actual microphone and room.

## Real elapsed time

```sh
make timer
make timer-renew
```

[PowerChecks.swift](../Tests/Interface/PowerChecks.swift) uses a synthetic session driver and the actual menu, event path and continuous clock. The first run paused 300.04 seconds after starting with background events. In the second run, the harness simulated an accepted request after eight seconds. It paused 300.08 seconds after renewal. The input events in these tests represent activity without a new accepted request. A real end-to-end conversation still depends on speech recognition and the intent classifier.

## Optional worker

Follow the [reader setup](build.md#optional-document-reader), then run `make test-reader`. [WorkerCheck](../Tests/WorkerCheck.swift) exercises the process boundary, two answers about fictional evidence, cancellation, quantity checks and unsupported claims. The worker exits after the check.

## Optional point cloud models

Build the app with its drawing helper and [prepare the local pack](visuals.md). The following check uses invented captions, the actual helper process and Metal. It never opens the microphone or a window.

```sh
python3 -B Tests/check_points.py /Applications/Skyfall.app
```

For the missing, truncated, incorrect digest and symbolic link cases alone, add `--invalid-only`. Those inputs live in a temporary model directory. With the pack present, the full check validates the two stages, point count, depth variation, cancellation, recovery from invalid captions and a clean shutdown. Use `SKYFALL_MODEL_PATH` to test a staged pack. Check cold and warm timings separately. The two columns start at the caption handoff and end at the first depth surface and the final volume. Neither includes recognizing a noun in speech or presenting it on the screen.

Also replay short and long requests on the panel. Include an unfinished noun, a changed destination, a second object, cancellation, a private request, a paused task and a return to an earlier stage. Measure the first panel frame, the first identified object, the complete volume and the completed desktop action independently. Verify that no extra redraws or inferences occur while the picture is held and that both helpers exit when paused. Compare identical recognizer and planner inputs with visuals on and off.

## Contributing a regression

Reproduce the problem with invented data. Keep the expected result independent of the planner. Include a failure case such as a changed selection, two similar names or an unavailable source. Run `make test` and the relevant specialized checks. Check the diff for machine paths, personal text, build products and embedded metadata before sharing anything.
