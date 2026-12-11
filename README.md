# PetSense for Mac

**A native macOS companion that adapts spoken replies to voice and optional facial-expression cues.**

Choose an animated cat or dog, start a hands-free conversation in English or Mandarin, and pause for the pet to reply. The camera is optional. If an expression suggests a different tone, the pet can respond more gently without assuming how the person feels. The bundled local mode does not require a cloud account or API key.

[Architecture](docs/architecture.md) · [Build for Mac](docs/build.md) · [Research appendix](docs/research.md) · [Privacy](docs/privacy.md)

## Engineering highlights

- **Multimodal response policy.** Local transcription, acoustic features and optional expression inference provide separate cues. The policy gives the user's words priority, falls back when signals are missing or conflict, and chooses both reply style and speech rhythm.
- **Native voice interaction.** SwiftUI and AppKit manage chat, microphone and camera controls. SceneKit renders ten animated characters. The app resumes listening after each reply in hands-free mode.
- **Local personalisation.** Custom commands and saved preferences persist on the Mac. They influence behaviour without retraining the language model.
- **Optional cloud integration.** Expression-linked Gemini mode sends this session's text and response guidance, not raw audio or camera frames. Gemini Live is a separate audio mode.

## Verify the implementation

Run `bash scripts/test-mac.sh` to check the seven expression-response routes, camera-off fallback and the text-only Gemini request contract. The Gemini checks use a stub, not a live account. The earlier MELD experiment is documented separately in the [research appendix](docs/research.md); it does not measure this app's webcam accuracy.

## Run or build

The complete local demo requires an Apple-silicon Mac with macOS 14 or later. This repository contains the native app source and character assets; the full local installation bundle is separate. See [build and runtime options](docs/build.md).

[Asset and dependency credits](docs/credits.md)
