# Portfolio summary

**PetSense — Native macOS Multimodal Companion**

Built a native macOS desktop companion with an animated 3D pet, hands-free English and Mandarin voice interaction, and on-device facial-expression sensing. Designed a response policy that combines voice and camera cues with the user's actual words to adjust what the pet says and how it says it. Integrated an optional Gemini mode that keeps recordings and camera frames on the device.

**Résumé version**

- Built a native macOS companion in SwiftUI, AppKit and SceneKit, integrating local speech recognition, facial-expression inference and adaptive spoken replies.
- Evaluated 11 multimodal configurations over three training seeds on MELD; the strongest model reached 43.77% test macro F1. Added automated checks for seven reply strategies, missing inputs and the optional Gemini request path.
