# PetSense · Mac portfolio edition

Open PetSense on an Apple-silicon Mac. Click the pet and choose **Start voice chat** to speak, or type in the chat window. Choose English or Mandarin before speaking. Camera is off initially; in English mode, turn on **Affect sensing** and **Use camera during chat** to try the original model. Video, voice, and saved preferences remain local. This mode detects pauses between utterances; accuracy and response speed depend on the Mac and input quality. The original emotion model is an English research model, not a measure of how someone really feels.

## Included components

- Chat: [Qwen2.5-1.5B-Instruct-GGUF](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF), Apache 2.0, commit `91cad51170dc346986eccefdc2dd33a9da36ead9`; [llama.cpp](https://github.com/ggml-org/llama.cpp/releases/tag/b13146), MIT, build `b13146`.
- Speech recognition: [OpenAI Whisper base](https://huggingface.co/openai/whisper-base), commit `e37978b90ca9030d5170a5c07aadb050351a65bb`; see the original [Whisper license](https://github.com/openai/whisper/blob/main/LICENSE) and upstream model card.
- English voice edition: [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) v1.0 (Apache 2.0), with `af_heart` and `bf_emma`; quantized export from [kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx/releases/tag/model-files-v1.0) and runtime 0.6.1. The runtime includes [ONNX Runtime](https://github.com/microsoft/onnxruntime/tree/v1.32.0), [phonemizer](https://github.com/bootphon/phonemizer) and [eSpeak NG](https://github.com/espeak-ng/espeak-ng) via [espeakng-loader](https://github.com/thewh1teagle/espeakng-loader). Upstream package notices are retained in `EnglishTTS/runtime`. Mandarin still uses the macOS voices. English playback automatically falls back to macOS speech if the bundled model fails.
- Original PetSense emotion checkpoint uses the same [BERT base uncased](https://huggingface.co/google-bert/bert-base-uncased) revision and [TorchVision ResNet-18](https://pytorch.org/vision/stable/models/generated/torchvision.models.resnet18.html) weights as the experiments. The app includes no MELD recordings or training data.
- Python environment: [Python Build Standalone](https://github.com/astral-sh/python-build-standalone/releases/tag/20261210) 3.12.16, PyTorch 2.8.0, TorchVision 0.23.0, Transformers 4.57.6. Individual notices are included with the bundled software.
- 3D pet model credits are in each `Vinish_*` resource folder.
# Local facial-expression model

The optional `FaceModel/face.onnx` is [OpenCV Zoo MobileFaceNet facial expression recognition](https://huggingface.co/opencv/facial_expression_recognition), implemented by Chengrui Wang. See the model card and the bundled OpenCV Zoo Apache 2.0 license. It runs on aligned face crops using the existing ONNX Runtime CPU library. It estimates visible expressions, not identity or how a person actually feels.

[YuNet](https://huggingface.co/opencv/face_detection_yunet) (MIT) detects one face and its landmarks; the headless OpenCV wheel provides the CPU face detector and image transforms. The runtime includes its upstream license and third-party notices.

The separate face, microphone and text paths and missing-input handling draw on the [PHILIA architecture](https://github.com/team-university-projects/PHILIA-emotionally-aware-conversational-companion) (MIT). PetSense implements its own conservative support decision and does not bundle PHILIA's model weights.
