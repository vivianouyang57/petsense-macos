# PetSense architecture

PetSense is a native Mac app with a local model worker. It separates input processing, response selection and speech playback so uncertain or missing cues do not stop a conversation.

| Stage | Implementation | What to inspect |
| --- | --- | --- |
| Conversation and desktop UI | SwiftUI/AppKit manage permissions, local voice turns and call state; SceneKit displays the floating pet. | [PetSense.swift](../desktop/PetSense.swift), [FloatingPet.swift](../desktop/FloatingPet.swift), [BundledVoice.swift](../desktop/BundledVoice.swift) |
| On-device cues | Whisper transcribes speech. Pitch and energy describe voice delivery. YuNet locates the face; MobileFaceNet estimates expressions across sampled frames. | [DesktopAffect.swift](../desktop/DesktopAffect.swift), [desktop_offline.py](../src/petsense_live_app/desktop_offline.py) |
| Reply policy and memory | The user's words take priority over inferred cues. The app chooses a reply approach and speech rhythm; explicit preferences and pet commands are stored locally. | [DesktopAffect.swift](../desktop/DesktopAffect.swift), [CompanionMemory.swift](../desktop/CompanionMemory.swift) |
| Generation and playback | A local bundled model or optional Gemini text endpoint generates the reply. Local speech renders it in the selected voice. | [BundledPetRuntime.swift](../desktop/BundledPetRuntime.swift), [GeminiCompanion.swift](../desktop/GeminiCompanion.swift) |

## Cloud boundary

Local voice keeps audio, camera frames and inference on the Mac. In Expression-linked voice, the app analyses the turn first, then sends the current transcript, recent conversation from that linked session, and a short response instruction to Gemini. It does not send recordings, images, expression scores or saved memories. Gemini Live is a separate mode that sends microphone audio and does not apply the on-device expression policy.

## Verification

[Core and adaptive-reply tests](../scripts/test-mac.sh) exercise case routing, conflicting or missing signals, and local preferences. [Stubbed Gemini checks](../desktop/GeminiCompanionChecks.swift) verify that the current response instruction is included, raw media stays out of the payload, and no extra request is accepted after hang-up or the request limit. These checks do not establish live API performance or facial-expression accuracy in the wild.
