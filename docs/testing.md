# Testing Skyfall

The [release checks](build.md#maintainer-checklist) cover the signed update path separately. Local test builds do not check GitHub for new versions.

These measurements come from a local regression run on Apple silicon with macOS 27. They exercise code paths and known examples. A passing test can mean the assistant safely declined an action. None of the figures below measures broad task success, battery life or live microphone accuracy.

## Reproduce the checks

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
| `make test` | 34 menu assertions passed | Start, stop, deadlines, repeated sessions and a simulated finishing request |
| `make preview` | 627 overlay assertions passed | AppKit and SwiftUI geometry, confirmation buttons, status and answer presentation |
| `make replay` | 448 of 448 requests across 160 of 160 sequences | Fixed-seed tables, schedules, inventory, invoice math, corrections and follow-up state |

[FixtureCheck.py](../Tests/FixtureCheck.py) starts each example server on loopback and closes it before starting the next one. It exercises HTTP behavior. Browser navigation, accessibility and real UI control require separate interactive checks. [Try the workflows](../Examples/README.md) with fictional data in a normal desktop session.

### Selected checks inside the suite

| Source | Result | Scope |
| --- | --- | --- |
| [IntentCheck](../Tests/IntentCheck.swift) | 72 background, 56 direct, 10 contextual examples, zero mismatches | Language rules on supplied text |
| [GuardCheck](../Tests/GuardCheck.swift) | 431 / 431 | App and browser targets, transcript stability, model proposals, queue limits and cancellation |
| [SessionCheck](../Tests/SessionCheck.swift) | 116 / 116 | Simulated app and URL dispatch, conversational requests, intent retries, queued tasks, interruptions and ambiguous Finder names |
| [RefinementCheck](../Tests/RefinementCheck.swift) | 421 / 421 | Follow-up edits to earlier answers |
| [MemoryCheck](../Tests/MemoryCheck.swift) | 511 assertions | Recall, filtering, validation and expiry cases |
| [ArchiveCheck](../Tests/ArchiveCheck.swift) | 5 isolated process starts | Synthetic encrypted exchanges, restart, pruning and expiry |
| [PageCheck](../Tests/PageCheck.swift) and [BrowserDataCheck](../Tests/BrowserDataCheck.swift) | 108 and 578 assertions | Page navigation rules and data reasoning |
| [IntegratedCheck](../Tests/IntegratedCheck.swift) | 475 / 475 | Combined workflow behavior on fixtures |

You can run a single executable with `python3 Tools/check.py GuardCheck`. The dashboard counts are overlapping views of this suite. They should not be summed into a total number of distinct tasks.

## Continuous speech and intent checks

A separate local exercise fed a 22.8-second synthetic English recording in 100 ms chunks to a temporary speaker profile, Parakeet and the session driver. The test intercepted app launches and URLs in memory. All 14 steps in the sequence reached the simulated handlers in order, including nine while the recording was still playing. The first step arrived after 4.0 seconds of audio. An adjacent duplicate app launch was coalesced. Real microphones, speech patterns, app load times and accessible controls can change those results.

Seven conversational requests with the installed local Gemma model and simulated app and URL handlers reached the expected targets. Some used the fast route. These examples assess the combined system on a small set of phrases. They do not measure the model in isolation. The automated checks above use fixtures for model output and include rejection of invented destinations.

## Speaker comparison

[The voice check](../Tests/Test.swift) builds temporary profiles for three speakers using seven public reference clips. It compares every profile against seven public test clips from [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models). Files are verified against [assets.json](../config/assets.json).

| Comparison | Accepted | Rejected |
| --- | ---: | ---: |
| Same speaker | 6 | 1 |
| Different speaker | 0 | 14 |

The missed same-speaker example matters. Very short requests and microphone changes can cause rejection. These comparisons reuse speakers and clips. They are too few to predict real-world error rates or resistance to replay.

The microphone adjustment tests use a temporary profile. They check that cancellation and stale audio cannot save changes, that a fourth sample must match, that saving leaves the original profile byte-for-byte intact, and that removing the profile also removes the adjustment. They do not measure how much an adjustment will help a particular speaker.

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
