#!/bin/bash
set -euo pipefail
here="$(cd -- "$(dirname -- "$0")" && pwd)"
repo="$(dirname -- "$here")"
output="${1:-$repo/build/PetSenseMac}"
mkdir -p -- "$output"
out="$(cd -- "$output" && pwd)"
app="$out/PetSense.app"
if [[ -e "$app" ]]; then
  echo "Already exists: $app. Choose a fresh build directory." >&2
  exit 1
fi
stage="$(mktemp -d "$out/.build.XXXXXX")"
build="$stage/PetSense.app/Contents"
mkdir -p "$build/MacOS" "$build/Resources"
install -m 0644 "$here/Info.plist" "$build/Info.plist"
for locale in en zh-Hans; do
  mkdir -p "$build/Resources/$locale.lproj"
  install -m 0644 "$here/$locale.lproj/InfoPlist.strings" "$build/Resources/$locale.lproj/InfoPlist.strings"
  plutil -lint "$build/Resources/$locale.lproj/InfoPlist.strings"
done
cats="${2:-$repo/assets/pets/Vinish_Cats}"
dogs="${3:-$repo/assets/pets/Vinish_Dogs}"
runtime="${5:-}"
english_tts="${6:-}"
face_model="${7:-}"
face_license="${8:-}"
face_detector="${9:-}"
face_detector_license="${10:-}"
face_runtime="${11:-}"
mkdir -p "$build/Resources/Vinish_Cats" "$build/Resources/Vinish_Dogs"
for model in siamese british-shorthair maine-coon bengal persian; do
  install -m 0644 "$cats/$model.glb" "$build/Resources/Vinish_Cats/$model.glb"
done
for model in german-shepherd labrador-retriever golden-retriever poodle corgi; do
  install -m 0644 "$dogs/$model.glb" "$build/Resources/Vinish_Dogs/$model.glb"
done
install -m 0644 "$cats/CREDITS.txt" "$build/Resources/Vinish_Cats/CREDITS.txt"
install -m 0644 "$dogs/CREDITS.txt" "$build/Resources/Vinish_Dogs/CREDITS.txt"
if [[ -n "${4:-}" ]]; then
  weights_src="$4"
  bundled="$build/Resources/EmotionWeights"
  mkdir -p "$bundled"
  for relative in features/active_features.json features/encoder_revision.json \
      features/07ad90aa68fe5e93/complete.json \
      experiments/gated_seed42_58b06c26572a/best.pt \
      experiments/gated_seed42_58b06c26572a/config.json \
      experiments/gated_seed42_58b06c26572a/done.json; do
    mkdir -p "$bundled/$(dirname -- "$relative")"
    install -m 0644 "$weights_src/$relative" "$bundled/$relative"
  done
  source_pkg="$build/Resources/EmotionSource/petsense_live_app"
  mkdir -p "$source_pkg"
  for module in __init__ data_audit demo_backend desktop_inference desktop_offline features models personalisation; do
    install -m 0644 "$repo/src/petsense_live_app/$module.py" "$source_pkg/$module.py"
  done
  install -m 0644 "$here/requirements-emotion.txt" "$build/Resources/EmotionSource/requirements.txt"
  if [[ -z "$runtime" ]]; then
    install -m 0755 "$here/setup-emotion.command" "$stage/Set Up Emotion.command"
  fi
fi
if [[ -n "$runtime" ]]; then
  [[ "$(uname -m)" == arm64 && -n "${4:-}" ]] || { echo 'The bundled runtime needs Apple silicon and matching PetSense weights.' >&2; exit 1; }
  for asset in ChatModel/qwen2.5-1.5b-instruct-q4_k_m.gguf SpeechModel/model.safetensors EmotionEncoders/bert/model.safetensors EmotionEncoders/torch/checkpoints/resnet18-f37072fd.pth; do
    [[ -s "$runtime/$asset" ]] || { echo "Missing $runtime/$asset" >&2; exit 1; }
  done
  for asset in ChatModel SpeechModel EmotionEncoders; do
    ditto "$runtime/$asset" "$build/Resources/$asset"
  done
  ditto "$runtime/python" "$build/Resources/Python"
  mkdir -p "$build/Resources/ChatEngine"
  cp -pP "$runtime/ChatEngine/llama-completion" "$runtime/ChatEngine/"*.dylib "$runtime/ChatEngine/LICENSE" "$build/Resources/ChatEngine/"
  install -m 0644 "$here/OFFLINE-ASSETS.md" "$build/Resources/OFFLINE-ASSETS.md"
  plutil -replace CFBundleShortVersionString -string '0.13.6' "$build/Info.plist"
  plutil -replace CFBundleVersion -string '22' "$build/Info.plist"
  if [[ -n "$english_tts" ]]; then
    voice_resources="$build/Resources/EnglishTTS"
    mkdir -p "$voice_resources/runtime"
    install -m 0644 "$english_tts/kokoro-v1.0.int8.onnx" "$voice_resources/model.onnx"
    "$runtime/python/bin/python3" -I -B "$here/prepare-english-voices.py" "$english_tts/voices-v1.0.bin" "$voice_resources/voices.npz"
    /usr/bin/rsync -a --exclude 'numpy' --exclude 'numpy-*.dist-info' --exclude 'numpy.libs' \
      --exclude 'bin' --exclude 'test' --exclude '__pycache__' "$english_tts/tts-runtime/" "$voice_resources/runtime/"
    install -m 0644 "$runtime/ChatModel/LICENSE" "$voice_resources/LICENSE-Kokoro.txt"
    plutil -replace CFBundleShortVersionString -string '0.17.4' "$build/Info.plist"
    plutil -replace CFBundleVersion -string '34' "$build/Info.plist"
  fi
fi
if [[ -n "$face_model" ]]; then
  [[ -n "$runtime" && -n "$english_tts" && -s "$face_model" && -s "$face_license" &&
     -s "$face_detector" && -s "$face_detector_license" && -s "$face_runtime/cv2/__init__.py" ]] || {
    echo 'Facial inference requires the bundled ONNX runtime and OpenCV assets (arguments 7–11).' >&2; exit 1;
  }
  [[ "$(shasum -a 256 "$face_model" | cut -d ' ' -f 1)" == '4f61307602fc089ce20488a31d4e4614e3c9753a7d6c41578c854858b183e1a9' ]] || {
    echo 'Unexpected OpenCV Zoo face model checksum.' >&2; exit 1;
  }
  [[ "$(shasum -a 256 "$face_detector" | cut -d ' ' -f 1)" == '8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4' ]] || {
    echo 'Unexpected OpenCV Zoo face detector checksum.' >&2; exit 1;
  }
  mkdir -p "$build/Resources/FaceModel"
  install -m 0644 "$face_model" "$build/Resources/FaceModel/face.onnx"
  install -m 0644 "$face_license" "$build/Resources/FaceModel/LICENSE-OpenCV-Zoo.txt"
  install -m 0644 "$face_detector" "$build/Resources/FaceModel/yunet.onnx"
  install -m 0644 "$face_detector_license" "$build/Resources/FaceModel/LICENSE-YuNet.txt"
  /usr/bin/rsync -a --exclude '__pycache__' "$face_runtime/" "$build/Resources/FaceModel/runtime/"
  plutil -replace CFBundleShortVersionString -string '0.17.7' "$build/Info.plist"
  plutil -replace CFBundleVersion -string '37' "$build/Info.plist"
fi
swiftc -swift-version 5 -parse-as-library -O -whole-module-optimization -module-cache-path "${PETSENSE_SWIFT_CACHE:-$stage/ModuleCache}" \
  -target "$(uname -m)-apple-macosx14.0" "$here/PetCore.swift" "$here/CompanionMemory.swift" "$here/SpeechTurnGate.swift" "$here/SiameseRig.swift" \
  "$here/FloatingPet.swift" "$here/DesktopAffect.swift" "$here/NativeRealtimeVoice.swift" "$here/GeminiCompanion.swift" \
  "$here/BundledPetRuntime.swift" "$here/BundledVoice.swift" "$here/PetSense.swift" -o "$build/MacOS/PetSense"
plutil -lint "$build/Info.plist"
codesign --force --sign - "$stage/PetSense.app"
codesign --verify --strict "$stage/PetSense.app"
mv -- "$stage/PetSense.app" "$app"
if [[ -n "${4:-}" && -z "$runtime" ]]; then
  install -m 0755 "$stage/Set Up Emotion.command" "$out/Set Up Emotion.command"
fi
printf '%s\n' "$app"
