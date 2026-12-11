"""Local English affect estimates for desktop turns, with no dialogue model."""
import argparse
import base64
import io
import json
from math import gcd
from pathlib import Path
import sys
from urllib.parse import urlsplit

MAX_REQUEST = 10_000_000


class DesktopAffect:
    def __init__(self, root, cache, setup=False):
        import torch
        from torchvision.models import resnet18, ResNet18_Weights
        from transformers import AutoModel, AutoTokenizer
        from .demo_backend import DemoBackend
        from .features import BERT_ID

        self.backend = DemoBackend(root, camera_only=True)
        self.torch = torch
        revision = json.loads((Path(root) / 'features' / 'encoder_revision.json').read_text())
        if revision.get('bert') != BERT_ID:
            raise ValueError('Incompatible English text encoder.')
        bundled_bert = cache / 'bert'
        bert_source = str(bundled_bert) if bundled_bert.is_dir() else BERT_ID
        bert = dict(revision=revision['bert_revision'], cache_dir=str(cache), local_files_only=not setup)
        self.tokenizer = AutoTokenizer.from_pretrained(bert_source, **bert)
        self.text = AutoModel.from_pretrained(bert_source, use_safetensors=True, **bert).eval()
        weights = ResNet18_Weights.IMAGENET1K_V1
        torch.hub.set_dir(str(cache / 'torch'))
        weights_file = cache / 'torch' / 'checkpoints' / Path(urlsplit(weights.url).path).name
        if not setup and not weights_file.is_file():
            raise FileNotFoundError('Run desktop emotion setup first.')
        self.visual = resnet18(weights=weights).eval()
        self.visual.fc = torch.nn.Identity()
        self.transform = weights.transforms()

    def predict(self, request):
        import numpy as np
        from PIL import Image, ImageOps
        from scipy.signal import resample_poly
        from .demo_backend import LABELS, normalise_sample
        from .features import frame_quality, FRAMES, RATE, SECONDS, waveform_mel
        if not isinstance(request, dict):
            raise ValueError('Expected one conversation turn.')
        text = request.get('text', '').strip()
        if not text or len(text) > 800:
            raise ValueError('An English transcript is required.')
        torch = self.torch
        quality = np.zeros(8, np.float32)
        available = np.asarray([[True, False, False]])
        video = np.zeros(512, np.float32)
        mel = np.zeros((64, 501), np.float32)

        mic = request.get('audio')
        if mic:
            rate = mic.get('rate')
            if not isinstance(rate, int) or not 8000 <= rate <= 96000:
                raise ValueError('Unsupported microphone sample rate.')
            raw = base64.b64decode(mic['samples'], validate=True)
            if len(raw) % 4 or len(raw) > 4 * rate * SECONDS:
                raise ValueError('Invalid microphone duration.')
            waveform = np.frombuffer(raw, dtype='<f4').copy()
            if len(waveform) >= max(1, rate // 100) and np.isfinite(waveform).all():
                divisor = gcd(rate, RATE)
                if rate != RATE:
                    waveform = resample_poly(waveform, RATE // divisor, rate // divisor).astype(np.float32)
                if float(np.sqrt(np.mean(waveform ** 2))) > 0.002:
                    mel, quality[3:6] = waveform_mel(waveform[:RATE * SECONDS])
                    available[0, 1] = True

        encoded_frames = request.get('frames', [])
        if not isinstance(encoded_frames, list) or len(encoded_frames) > FRAMES:
            raise ValueError('Unexpected number of camera frames.')
        if encoded_frames:
            frames = []
            for encoded in encoded_frames:
                raw = base64.b64decode(encoded, validate=True)
                if len(raw) > 256_000:
                    raise ValueError('Camera frame too large.')
                with Image.open(io.BytesIO(raw)) as im:
                    if im.format != 'JPEG' or im.size != (256, 256):
                        raise ValueError('Expected a 256 by 256 JPEG frame.')
                    frames.append(np.asarray(ImageOps.exif_transpose(im).convert('RGB')))
            frames = np.stack(frames)
            quality[:3] = frame_quality(frames)
            with torch.inference_mode():
                video = self.visual(self.transform(torch.from_numpy(frames).permute(0, 3, 1, 2))).mean(0).numpy()
            available[0, 2] = True

        tokens = self.tokenizer([text], truncation=True, max_length=128, return_tensors='pt')
        quality[6:] = tokens['attention_mask'].sum().item() / 128, 1.0
        with torch.inference_mode():
            embedding = self.text(**tokens).last_hidden_state[:, 0].float().numpy()
            batch = normalise_sample(dict(text=embedding, video=video[None], mel=mel[None],
                                          quality=quality[None], available=available),
                                     0, self.backend.done['quality_normalisation'])
            logits = self.backend.model({k: torch.from_numpy(v) for k, v in batch.items()})
            prob = torch.softmax(logits[0] / self.backend.done['temperature_from_dev'], 0)
        if not torch.isfinite(prob).all():
            raise ValueError('Invalid classifier output.')
        confidence, label = prob.max(0)
        return dict(label=LABELS[int(label)], confidence=float(confidence),
                    accepted=float(confidence) >= self.backend.done['review_threshold_from_dev'],
                    audio=bool(available[0, 1]), video=bool(available[0, 2]))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', required=True, type=Path)
    parser.add_argument('--cache', required=True, type=Path)
    parser.add_argument('--prepare', action='store_true')
    args = parser.parse_args()
    model = DesktopAffect(args.root, args.cache, setup=args.prepare)
    if args.prepare:
        print(json.dumps(model.predict({'text': 'I am glad to see you.'}), allow_nan=False))
        return
    # No media is written to disk and no transcript remains after its request.
    for raw in iter(lambda: sys.stdin.buffer.readline(MAX_REQUEST + 1), b''):
        if len(raw) > MAX_REQUEST or not raw.endswith(b'\n'):
            print('{"error":"invalid_request"}', flush=True)
            break
        try:
            print(json.dumps(model.predict(json.loads(raw)), allow_nan=False), flush=True)
        except (KeyError, TypeError, ValueError, RuntimeError, OSError):
            print('{"error":"inference_failed"}', flush=True)


if __name__ == '__main__':
    main()
