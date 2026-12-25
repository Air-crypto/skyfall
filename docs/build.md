# Build Skyfall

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
| Package | [package.py](../Tools/package.py) creates the app in a staging directory and verifies its signature before moving it into place. The production package leaves diagnostic control disabled. |

To use a disk image already on hand, set `SKYFALL_DMG` to its absolute path. The same checks apply. The cached runtime, downloaded model and build output stay in `.build/`. `make clean` removes that directory, including optional downloaded weights. Installed apps and Application Support data are separate.

## Sign and install

1. Use a code-signing identity in your macOS login keychain. `security find-identity -v -p codesigning` lists available identities. Keep the private key and signing details on your Mac.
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

## Update the local app

This fork has a separate bundle identifier. Installing the upstream release would switch you back to the upstream app. To keep these features, review the changes to the fork, update the checkout, rebuild with the same signing identity, quit the old app and replace it in Applications. Check that the permissions are still enabled. macOS may require new grants if the code-signing identity changes.

For a non-prompting permission check on the installed app, run `/Applications/Skyfall.app/Contents/MacOS/Skyfall --access-check`. The status may include local window context. Keep the output private.

## Troubleshooting

- **Runtime verification failed.** Keep the verification checks enabled. Verify your upstream version and retry with a clean build directory.
- **Unknown developer or lost permissions.** Verify the bundle, signing identity and install location. Do not disable Gatekeeper or system privacy controls.
- **Voice profile unavailable.** Start Skyfall, check microphone access and wait for the local voice stack. Use a normal speaking voice in a quiet room.
- **No follow-up action.** Bring the original document to the front and name the target explicitly. Skyfall pauses if it cannot verify what an earlier reference points to.
