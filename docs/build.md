# Build and runtime options

## Basic source build

On a Mac with the Xcode command-line tools installed:

```sh
bash desktop/build.sh "$PWD/build/PetSenseMac"
```

This builds an ad hoc-signed app using the repository's ten GLB character files. The source-only build uses macOS speech and can connect to a local Ollama model. It does not include the local Python/model runtime. To rebuild into an existing folder, choose a new build path rather than overwriting the original app.

## Bundled portfolio build

The fully provisioned Apple-silicon build includes an offline chat model, bilingual Whisper transcription, local expression inference and English voices. Its build script accepts the saved English research weights, the runtime directory, the Kokoro runtime, both OpenCV model files and their licenses, and the headless OpenCV runtime:

```text
desktop/build.sh OUT CATS DOGS EMOTION_WEIGHTS OFFLINE_RUNTIME ENGLISH_TTS \
  FACE_EXPRESSION_MODEL FACE_EXPRESSION_LICENSE FACE_DETECTOR FACE_DETECTOR_LICENSE FACE_RUNTIME
```

See [offline components](../desktop/OFFLINE-ASSETS.md) and the build script for the required asset layouts. Model binaries, training recordings, and the prebuilt Python environment are not committed to GitHub. The repository does not contain a Gemini key.

## Verification and distribution

```sh
bash scripts/test-mac.sh
```

The test suite checks routing for all seven expression categories, camera-off fallback, preferences, and Gemini request/response handling with a stub server. The code was tested locally; the latest Gemini integration has not been validated on a live API key in these tests.

A source build's ad hoc signature is suitable for local development, not a notarized public installer. For external distribution, plan Developer ID signing, notarization, a fresh-Mac smoke test and a review of licenses for the specific components bundled in the installer.
