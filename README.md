# PetSense for Mac

**A native 3D desktop companion with on-device voice and expression sensing.**

PetSense adapts how it replies using what you say, acoustic cues, and optional camera input. It supports hands-free English and Mandarin conversation, with a choice of ten animated cats and dogs. Everything essential to the local experience works without a Gemini key in the bundled Mac build.

[Architecture and evaluation](docs/research.md) · [Build for Mac](docs/build.md) · [Privacy](docs/privacy.md)

## Engineering highlights

- **Local multimodal inference.** Whisper transcription, pitch and energy analysis, and optional facial-expression inference produce separate cues. The response policy handles missing or conflicting inputs, prioritises what the user says, and chooses both the reply approach and speech rhythm.
- **Native desktop experience.** SwiftUI and AppKit handle chat and call controls; SceneKit renders the floating, animated pet. Voice resumes listening after each reply, without another button press.
- **Personalisation.** The pet remembers explicitly taught commands and preferences on the Mac. This changes its behaviour without retraining the language model.
- **Optional Gemini.** Gemini Live handles audio conversation. The separate Expression-linked mode sends only transcripts and reply guidance after local analysis, and reads the reply in the selected local voice.

## Evaluation

The research stage compared eleven text, audio and video configurations across three seeds on MELD. Text plus audio achieved **43.77% mean test macro F1**, versus **43.30%** for the quality-aware gate. This benchmark is separate from the desktop app's webcam behaviour. Automated checks cover all seven expression-response routes, missing-camera fallback, and the text-only Gemini request contract. See [research notes](docs/research.md) for the comparison and its limitations.

## Run or build

The complete local demo requires an Apple-silicon Mac with macOS 14 or later. This repository contains the native app source and character assets; the full local installation bundle is separate. See [build and runtime options](docs/build.md).

[Asset and dependency credits](docs/credits.md)
