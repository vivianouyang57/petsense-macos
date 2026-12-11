# Selected engineering projects

Choose the lead project by the role. The same portfolio can show applied AI, full-stack product engineering or short-video ranking without presenting the three as one product.

| Target role | Lead project | Supporting project |
| --- | --- | --- |
| Applied AI Engineer · LLM Application Engineer · Conversational AI | [PetSense](../README.md) — on-device sensing, dialogue policy, local speech, optional cloud inference | [Citizen Science Platform](https://github.com/vivianouyang57/citizen-science-platform) — model-assisted workflow inside a full-stack product |
| AI Full-Stack Engineer · Product Engineer | [Citizen Science Platform](https://github.com/vivianouyang57/citizen-science-platform) — React, Spring Boot, PostgreSQL and FastAPI; authenticated review and publication | [PetSense](../README.md) — a native client with permissions, state management and model integration |
| TikTok growth · Recommendation · Feed experimentation | [Short-Video Feed Lab](https://github.com/vivianouyang57/short-video-recommender) — candidate retrieval, preference-aware reranking and held-out evaluation | [PetSense](../README.md) — multimodal prototyping and fallback design |

## Résumé copy

**PetSense — Applied AI / macOS**

- Built a native macOS companion that combines on-device speech recognition, acoustic features and optional facial-expression cues to adapt spoken replies in English and Mandarin.
- Implemented a response policy for seven expression categories and uncertain or missing inputs. Added automated tests for reply routing and an optional Gemini integration that keeps camera frames and audio on the device.

**Citizen Science Platform — Full-stack product**

- Team project: a React, Spring Boot and PostgreSQL platform with photo submission, role-based review and publication to a public map. A separate FastAPI service provides model-assisted identification.
- Technical discussion: show the permission boundary between original evidence and the public map, then walk through review, archive and restore. See the [recorded demo](https://vivianouyang57.github.io/citizen-science-platform/docs/media/watch.html).

**Short-Video Feed Lab — Ranking and evaluation**

- Built a short-video feed prototype that reorders clips based on explicit topic requests; compared six ranking approaches on title, cover and interaction signals.
- Evaluated ranking on 1,000 held-out users and tested reranking with 120 fixed requests. Used the results to separate a candidate retrieval problem from a reranking problem. [Try the prototype](https://vivianouyang57.github.io/short-video-recommender/).
