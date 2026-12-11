# PetSense

PetSense is a native macOS desktop companion that changes how it responds based on what you say, how you say it, and optional facial-expression cues. Choose a 3D cat or dog, speak in English or Mandarin, and turn the camera off whenever you want.

## See what it does

- **Voice:** start once, speak naturally, and pause for the pet to answer. Local chat does not need a Gemini key.
- **Responsive conversation:** the pet can celebrate good news, listen without rushing into advice, or offer quiet company. Clear words take precedence over uncertain signals.
- **Companion memory:** teach custom commands and save preferences locally. This changes how the pet responds; it does not retrain the model.
- **Optional Gemini:** either use Gemini Live audio, or use Expression-linked mode, which sends transcripts and response guidance after local analysis. It does not upload audio or camera frames in this second mode. Enter your own key only if you elect to use a Gemini option.
- **Desktop presence:** five cats and five dogs, with a movable 3D companion and lightweight call controls.

## How it works

SwiftUI, AppKit and SceneKit manage the pet and its controls. In local voice mode, Whisper transcribes each turn, acoustic features describe aspects of voice delivery, and optional YuNet and MobileFaceNet inference supplies facial-expression cues. A response policy selects the approach and delivery before the local or Gemini model replies. Face-model labels are not claims about someone's inner state.

The research behind the project compares audio, text, and video on MELD. [Experiment notes](docs/research.md) distinguish the offline benchmark from real-world camera use.

## Run or build

The complete local demo requires an Apple-silicon Mac with macOS 14 or later. This repository contains source and the attributed 3D assets, not the full installation bundle. See [Build and runtime options](docs/build.md), [Privacy](docs/privacy.md), and [Third-party credits](docs/credits.md).

The current Mac build uses hands-free turn-taking for expression-linked replies. Screen understanding, automatic model retraining, and real-pet digital twins are not implemented.
