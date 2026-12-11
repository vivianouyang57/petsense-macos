#!/bin/bash
set -euo pipefail

here="$(cd -- "$(dirname -- "$0")" && pwd)"
resources="$here/PetSense.app/Contents/Resources"
data_dir="$HOME/Library/Application Support/PetSense/EmotionRuntime"
source_dir="$resources/EmotionSource"
weights_dir="$resources/EmotionWeights"
[[ -f "$weights_dir/features/active_features.json" ]] || { echo "Keep this setup file beside PetSense.app."; exit 1; }
printf '%s\n' 'This optional setup downloads Python libraries and the original English BERT/ResNet encoders.' \
    'It does not upload recordings, download MELD media, or retrain your model.'
read -r -p 'Continue? [y/N] ' proceed
[[ "$proceed" = y || "$proceed" = Y ]] || exit 0
python=""
for candidate in /opt/homebrew/bin/python3.13 /opt/homebrew/bin/python3.12 \
    /Library/Frameworks/Python.framework/Versions/3.13/bin/python3 \
    /Library/Frameworks/Python.framework/Versions/3.12/bin/python3 \
    /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if [[ -x "$candidate" ]]; then
    python="$candidate"
    break
  fi
done
if [[ -z "$python" ]]; then
  echo 'Install Python 3.12 or 3.13 (Apple Silicon), then run this file again.'
  exit 1
fi
mkdir -p "$data_dir"
if [[ ! -x "$data_dir/venv/bin/python3" ]]; then
  "$python" -m venv "$data_dir/venv"
fi
venv="$data_dir/venv/bin/python3"
"$venv" -m pip install --disable-pip-version-check -r "$source_dir/requirements.txt"
PYTHONPATH="$source_dir" HF_HUB_DISABLE_TELEMETRY=1 \
  "$venv" -m petsense_live_app.desktop_inference --prepare --root "$weights_dir" --cache "$data_dir/cache"
touch "$data_dir/ready"
printf '%s\n' 'Ready. Reopen PetSense, select English, and open Voice and camera.'
