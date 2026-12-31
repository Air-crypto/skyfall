# Third-party notices

Skyfall is an independent derivative of [PycKamil/skyfall v0.3.1](https://github.com/PycKamil/skyfall/tree/0a81ba1096de849c6325734f5a9dd451b71a54a7) by Kamil Pyć and contributors. The original [MIT license](LICENSE) is included verbatim. The fork changes the app, voice processing, session logic, tests and build system. It omits the upstream updater and command-line distribution.

## Offline geographic data

The globe uses public domain [Natural Earth](https://www.naturalearthdata.com/about/terms-of-use/)
1:110m land and 1:10m populated places data. The bundled city index and sampled
land mask can be regenerated with `Tools/visual_data.py`. macOS supplies the time zone table.

## Runtime and app resources

The build extracts four libraries, the app icon, localization and onboarding resources, keyboard mapping and model manifest from the [signed upstream release](https://github.com/PycKamil/skyfall/releases/tag/v0.3.1). [The runtime inventory](config/runtime-files.json) lists the exact distributed files and SHA-256 digests. [The upstream lockfile](config/runtime.lock) records the library versions and hashes before signing.

| Component | Terms and source |
| --- | --- |
| LiteRT LM 0.21.0.dev20261217 and Apple Core AI dispatch 2.6.0.dev20261218 | [Google AI Edge LiteRT](https://github.com/google-ai-edge/LiteRT), Apache-2.0 |
| sherpa-onnx 2.0.4 C API, including its upstream header | [k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/LICENSE), Apache-2.0 |
| ONNX Runtime, supplied with sherpa-onnx | [Microsoft ONNX Runtime](https://github.com/microsoft/onnxruntime/blob/main/LICENSE), MIT |
| ONNX Runtime C interface for the optional Metal speech preview | [Unmodified API v12 header](https://github.com/microsoft/onnxruntime/blob/v1.12.1/include/onnxruntime/core/session/onnxruntime_c_api.h), [Microsoft MIT license](licenses/onnx-license.txt) |
| Sparkle 2.11.1 in downloadable releases | [Sparkle](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1), MIT and bundled third-party notices. The full license ships in `Contents/Resources/Sparkle-LICENSE.txt`. |

## Model downloads

These artifacts have separate terms. No model weights or sample recordings are stored in this repository. Review the terms from each publisher before use or redistribution.

| Component | Source |
| --- | --- |
| Gemma 4 E2B Skyfall, Core AI, 4k | [Fine-tune by Kamil Pyć](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai#licence) of Google's Gemma 4 E2B, Apache-2.0 |
| NVIDIA Parakeet TDT 0.6B v3, int8 | [NVIDIA](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), CC-BY-4.0 weights, [sherpa-onnx export](https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models), Apache-2.0 packaging |
| Silero VAD v5 | [Silero](https://github.com/snakers4/silero-vad/blob/master/LICENSE), MIT |
| ERes2Net English speaker embeddings at 16 kHz and optional speaker test WAVs | [3D-Speaker](https://github.com/modelscope/3D-Speaker) via [sherpa-onnx speaker assets](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models). See the original publishers for model, dataset and sample terms. |
| Optional Qwen3.5-4B Q4_K_M | [Qwen](https://huggingface.co/Qwen/Qwen3.5-4B), [GGUF conversion](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/tree/8d43d974efc48399cb58957ad49c8b26bf5a109c), Apache-2.0 |

Checksums are in [models.lock](config/models.lock), [speaker.lock](config/speaker.lock), [assets.json](config/assets.json) and [Reader-model.txt](licenses/Reader-model.txt).

## Optional local 3D models

The [model layout](config/visual-pack.json) and [offline preparation tool](Tools/prepare_points.py)
pin public files by revision, byte count and SHA-256. Skyfall fetches the
weights directly from their publishers on Hugging Face when automatic 3D
downloads and Visual Answers are enabled. Review the terms and limitations
at the sources before use.

| Component | Source and terms |
| --- | --- |
| CLIP ViT-L/14 text encoder and tokenizer | [OpenAI model card](https://huggingface.co/openai/clip-vit-large-patch14) and [CLIP repository license](https://github.com/openai/CLIP/blob/main/LICENSE) |
| SDXS-512 DreamShaper denoiser and decoder | [IDKiro](https://huggingface.co/IDKiro/sdxs-512-dreamshaper), OpenRAIL++ |
| Depth Anything V2 Small | [Depth Anything](https://huggingface.co/depth-anything/Depth-Anything-V2-Small-hf), Apache 2.0 |
| TripoSR | [Stability AI and Tripo AI](https://huggingface.co/stabilityai/TripoSR), [MIT](https://github.com/VAST-AI-Research/TripoSR/blob/main/LICENSE) |

See [Local 3D visuals](docs/visuals.md) for the processing stages and storage.

## Optional local reader

The worker can use a locally installed [llama.cpp](https://github.com/ggml-org/llama.cpp), [ggml](https://github.com/ggml-org/ggml) and LLVM OpenMP runtime. The build copies the installed license files alongside the libraries. Reference texts are included for [llama.cpp](licenses/llama.cpp-license.txt), [ggml](licenses/ggml-license.txt) and [OpenMP](licenses/libomp-license.txt).

Apple system frameworks and fonts are supplied by macOS. Interface examples were rendered from the app's own views with fictional content.
