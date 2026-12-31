# Build Skyfall

For a ready-to-use app with signed updates, follow the [disk image instructions](../README.md#install-on-macos-27-or-later). No developer tools or Homebrew installation is needed to use the downloaded app.

Use an Apple silicon Mac running macOS 27 or later, a native arm64 terminal, Apple developer tools with Swift 6.1 or later, Python 3.9 or later and Make. The core build uses only the Python standard library. The optional reader adds Homebrew dependencies.

Start from a local checkout in a visible folder. The document reader intentionally skips paths with hidden components. Keep enough free space for the build, around 3.7 GB of onboarding downloads and any models you choose to add.

## Inspect a build

```sh
make app
make test
make preview
```

The build produces `.build/Skyfall.app`. Without a signing identity the package has an ad hoc signature. Use that build to inspect the bundle and run the checks. A stable signing identity is preferable before granting microphone or desktop access.

| Step | What happens |
| --- | --- |
| Runtime | [runtime.py](../Tools/runtime.py) fetches the pinned [v0.3.1 disk image](https://github.com/PycKamil/skyfall/releases/tag/v0.3.1) over HTTPS, checks the digest, mounts read-only and verifies the original bundle signature, identifier, team and executable hash. |
| Resources | [The allowlist](../config/runtime-files.json) covers four dynamic libraries and the app resources. The build verifies every selected file before linking and packaging. It never launches the upstream app. |
| Swift | [build.py](../Tools/build.py) compiles the Swift sources into six supporting modules and one app executable. The app, session and onboarding modules use Swift 5 language mode. The other modules use Swift 6 mode. |
| Speaker model | [fetch.py](../Tools/fetch.py) verifies the ERes2Net model against [assets.json](../config/assets.json). Tests can fetch the public WAV fixtures separately. |
| Package | [package.py](../Tools/package.py) stages the app, signs the visual helper and verifies the bundle before moving it into place. The production package leaves diagnostic control disabled. A bundled layout lets the app prepare the [3D model pack](visuals.md) automatically. |

To use a disk image already on hand, set `SKYFALL_DMG` to its absolute path. The same checks apply. The cached runtime, downloaded model and build output stay in `.build/`. `make clean` removes that directory, including optional downloaded weights. Installed apps and Application Support data are separate.

## Sign and install

1. Use a code-signing identity in your macOS login keychain. `security find-identity -p codesigning` lists identities, including self-signed ones that the valid-only filter can omit. Keep the private key and signing details on your Mac.
2. Export `SIGNING_IDENTITY` as the 40-character certificate fingerprint and build the package.

```sh
export SIGNING_IDENTITY='replace-with-your-code-signing-certificate-fingerprint'
make app
codesign --verify --deep --strict .build/Skyfall.app
```

3. Quit any running Skyfall instance. Copy `.build/Skyfall.app` to Applications. The original upstream app uses the same filename. Keep a backup before replacing a different build.
4. Launch from Applications. Complete the model setup, review the model licenses and grant only the permissions you intend to use. The app uses microphone input for speech, Accessibility for computer control, and screen recording for screen context.
5. Choose **Start Skyfall** from the menu bar. Open **Voice profile…** when Parakeet is ready. Click **Start enrollment**, read the four prompts and choose **Save my voice** only if you spoke them all. Use **Test my voice** to check the match with commands disabled.
6. Start with **Just Show Me**. Select a broader action policy only after reviewing how the app behaves. See [privacy and controls](privacy.md).

## Optional document reader

The core build handles structured reading, calculations and follow-ups. A separate text-only worker can help with supported open-ended document questions. It reads bounded text through pipes. It has no desktop action interface.

The worker depends on the Homebrew layouts of `llama.cpp`, `ggml` and `libomp`. The build has been exercised with versions 10470, 0.20.2 and 22.1.8 respectively. These dependencies can change. Review differences before adapting the library allowlist.

```sh
brew install llama.cpp ggml libomp
make app-reader
```

Use the same signing environment as above. This target includes the worker and its libraries. It does not install weights. After reviewing the [Qwen model and license](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/tree/8d43d974efc48399cb58957ad49c8b26bf5a109c), run the following to fetch, verify and install the optional 3.03 GB Q4_K_M file. Allow extra space for chunks and assembly.

```sh
python3 Tools/model_fetch.py
python3 Tools/install_reader.py
make test-reader
```

The installer checks the digest and refuses to overwrite an existing model. The app checks the weights again before starting the worker. The [notice file](../licenses/Reader-model.txt) identifies the exact model revision.

## Updates and release builds

For a local source build, review changes to this fork, update the checkout, rebuild with the same signing identity, quit the old app and replace it in Applications. This fork has a separate identifier from upstream. Switching between source builds, upstream and this fork’s releases can require new permissions. If you switch from a source build with a bundled speaker model, check **Settings → Models** and complete the voice download.

The downloadable app uses [Sparkle](https://sparkle-project.org/documentation/) with a pinned public key. The app requires a signed feed for its bundle ID and verifies the archive before extraction. Automatic checks and downloads are on by default. An active session delays the automatic restart. An update that is already prepared may still install on quit.

For a non-prompting permission check on the installed app, run `/Applications/Skyfall.app/Contents/MacOS/Skyfall --access-check`. The status may include local window context. Keep the output private.

### Maintainer checklist

1. Keep the app’s signing identity, bundle ID and installation path stable. Retain the separate Sparkle signing key in Keychain. The public key, account label and feed location are in [sparkle.py](../Tools/sparkle.py). An independent fork needs its own feed, identifier and signing keys.
2. Increment both `VERSION` and `BUILD_NUMBER` in [package.py](../Tools/package.py). Choose a build number higher than every preview on the same feed, including previews with the same version string. Run the [regression tests](testing.md). Install the reader build dependencies above and set `SIGNING_IDENTITY` locally.
3. Run `make release`. This includes the portable reader, fetches a checksum-pinned Sparkle framework, and adds the speaker model to the first-run download manifest. The release checks verify the app identity, updater callbacks, model manifest, disk image and both Ed25519 signatures. A changed byte must invalidate each signature.
4. Inspect the image and scan the source and package for private data. Tag the exact commit as `v<version>`. Upload `Skyfall.dmg`, `appcast.xml` and `SHA256SUMS` from `.build/releases/v<version>/` to one draft GitHub release. Check all three hashes before publishing as **Latest**. Preserve the names and signed bytes.
5. Verify the public download, then test an upgrade from the previous version in Applications. Check the new version, privacy grants and saved settings. Keep prior releases available for recovery.

## Troubleshooting

- **Runtime verification failed.** Keep the verification checks enabled. Verify your upstream version and retry with a clean build directory.
- **Unknown developer or lost permissions.** Verify the bundle, signing identity and install location. Do not disable Gatekeeper or system privacy controls.
- **Voice profile unavailable.** Start Skyfall, check microphone access and wait for the local voice stack. Use a normal speaking voice in a quiet room.
- **Speech is ignored.** Open **Voice profile… → Test my voice**. Speak a full request without a long pause. A result shows the segment length and whether the check failed on duration, level, voice match or consistency. If your usual microphone produces repeated mismatches, choose **Improve match…**, authenticate on your Mac and read four prompts. Save only if you spoke all four. Finish testing or close the window to resume commands.
- **No follow-up action.** Bring the original document to the front and name the target explicitly. Skyfall pauses if it cannot verify what an earlier reference points to.
