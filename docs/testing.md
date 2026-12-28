# Testing Skyfall

The [release checks](build.md#maintainer-checklist) cover the signed update path separately. Local test builds do not check GitHub for new versions.

These measurements come from a local regression run on Apple silicon with macOS 27. They exercise code paths and known examples. A passing test can mean the assistant safely declined an action. None of the figures below measures broad task success, battery life or live microphone accuracy.

## Reproduce the checks

### Local intent scoring

With the local Gemma model installed, run `python3 -B Tools/check.py DirectIntentCheck --check-order` to evaluate a cached prompt and fixed vocabulary. The optional second pass reverses the scoring API's token order and compares scores by meaning. Its time is excluded from the reported latency. The benchmark does not post actions, sample the microphone or capture windows.

The [scoring examples](../Tests/Scoring) distinguish launching an app, visiting a site, searching for a query, withdrawing an instruction and everything outside this single-step task. A bare search provider counts as a site. The last class includes both conversation and legitimate requests that require a different planner. A class alone never grants permission to act. The combined experiment uses local evidence when available, then requires a gap of more than 1.5 between the best and second-best log scores. The raw model and checks-only baselines use the same phrases.

Use the 168 development cases for iteration. The 100 reserved cases and 80 informal follow-up cases have now been evaluated. Bring new examples before making another claim about unseen requests. The follow-up also measures a veto that can withhold a proposal without substituting a different action. It leaves an explicit retraction intact. Results can depend on installed apps. The scoring and combined timings exclude model startup, speech recognition, identity checks and app response.

To compare with the earlier dynamic list, run `python3 -B Tools/check.py IntentScoringCheck`. This older check reverses the vocabulary inside the instructions. DirectIntentCheck keeps the instructions unchanged and reverses only the scoring API token array. That isolates order dependence from prompt changes.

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
| `make test` | 26 Swift test executables passed | Request handling, arithmetic, documents, workflow guards, memory, browser logic, session state and speaker comparisons |
| `make test` | 159 fixture files verified, four loopback sites checked | SHA-256 manifests, expected page bytes, host and path checks, content policy |
| `make test` | 46 menu assertions passed | Start, stop, deadlines, repeated sessions, menu state and a simulated finishing request |
| `make preview` | 627 overlay assertions passed | AppKit and SwiftUI geometry, confirmation buttons, status and answer presentation |
| `make replay` | 448 of 448 requests across 160 of 160 sequences | Fixed-seed tables, schedules, inventory, invoice math, corrections and follow-up state |

[FixtureCheck.py](../Tests/FixtureCheck.py) starts each example server on loopback and closes it before starting the next one. It exercises HTTP behavior. Browser navigation, accessibility and real UI control require separate interactive checks. [Try the workflows](../Examples/README.md) with fictional data in a normal desktop session.

### Selected checks inside the suite

| Source | Result | Scope |
| --- | --- | --- |
| [IntentCheck](../Tests/IntentCheck.swift) | 72 background, 56 direct, 10 contextual examples, zero mismatches | Language rules on supplied text |
| [GuardCheck](../Tests/GuardCheck.swift) | 3,121 / 3,121 | App and browser targets, transcript stability, speaker boundaries, model proposals, queue limits and cancellation |
| [SessionCheck](../Tests/SessionCheck.swift) | 136 / 136 | Simulated app and URL dispatch, conversational requests, intent retries, queued tasks, interruptions and ambiguous Finder names |
| [RefinementCheck](../Tests/RefinementCheck.swift) | 421 / 421 | Follow-up edits to earlier answers |
| [MemoryCheck](../Tests/MemoryCheck.swift) | 511 assertions | Recall, filtering, validation and expiry cases |
| [ArchiveCheck](../Tests/ArchiveCheck.swift) | 5 isolated process starts | Synthetic encrypted exchanges, restart, pruning and expiry |
| [PageCheck](../Tests/PageCheck.swift) and [BrowserDataCheck](../Tests/BrowserDataCheck.swift) | 132 and 578 assertions | Page navigation rules and data reasoning |
| [IntegratedCheck](../Tests/IntegratedCheck.swift) | 475 / 475 | Combined workflow behavior on fixtures |

You can run a single executable with `python3 Tools/check.py GuardCheck`. The dashboard counts are overlapping views of this suite. They should not be summed into a total number of distinct tasks.

## Continuous speech and intent checks

The speech checks use temporary profiles and local input files. No live mic or desktop is needed. The guard tests cover corrections that keep the original browser and search provider, named asides, spoken vetoes, and the quiet boundary before a reversible switch. The session checks inject app launch, URL, input and screen handlers. They also force the model to propose a launch for a visibility question, which the session must refuse.

Check speech continuity with a lost audio packet, an overrun, a change of device and a reset during a speaker check. A spoken suffix must never become a separate request after a gap. For app corrections, test both a successful return to the original window and an interrupted one. Changing the front window or typing during the return should block a replacement, including when the final transcript arrives.

In timing experiments, record the last foreground speech sample, the first reversible preview, the confirmed end of the segment, final verification and recognition, and the first observed change in the target app. A preview may precede the end of a multi-step utterance. A simulated handler can measure dispatch time only. Measuring a visible result requires a separate run on a real desktop.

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

## Contributing a regression

Reproduce the problem with invented data. Keep the expected result independent of the planner. Include a failure case such as a changed selection, two similar names or an unavailable source. Run `make test` and the relevant specialized checks. Check the diff for machine paths, personal text, build products and embedded metadata before sharing anything.
