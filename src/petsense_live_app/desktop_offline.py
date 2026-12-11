"""Private, offline worker for the native desktop app. Requests use stdin only."""
import base64
import codecs
import io
import json
import math
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import time
import wave

MAX_REQUEST = 10_000_000


class Worker:
    def __init__(self, assets):
        self.assets = assets
        self.affect = None
        self.whisper = None
        self.tts = None
        self.face_session = None
        self.face_detector = None

    def transcribe(self, request):
        import numpy as np
        import torch
        from transformers import WhisperForConditionalGeneration, WhisperProcessor
        data = base64.b64decode(request['pcm'], validate=True)
        if len(data) % 2 or not 3200 <= len(data) <= 24 * 16000 * 2:
            raise ValueError('Expected up to 24 seconds of 16 kHz mono PCM.')
        language = {'en': 'english', 'zh': 'chinese'}[request['language']]
        samples = np.frombuffer(data, dtype='<i2').astype(np.float32) / 32768
        if self.whisper is None:
            model_dir = self.assets / 'SpeechModel'
            torch.set_num_threads(4)
            self.whisper = (WhisperProcessor.from_pretrained(model_dir, local_files_only=True),
                            WhisperForConditionalGeneration.from_pretrained(model_dir, local_files_only=True).eval())
        processor, model = self.whisper
        features = processor(samples, sampling_rate=16000, return_tensors='pt', return_attention_mask=True)
        with torch.inference_mode():
            token_ids = model.generate(input_features=features.input_features, attention_mask=features.attention_mask,
                                       language=language, task='transcribe', max_new_tokens=164)
        return {'text': processor.batch_decode(token_ids, skip_special_tokens=True)[0].strip()[:800]}

    def emotion(self, request):
        if self.affect is None:
            import torch
            from .desktop_inference import DesktopAffect
            torch.set_num_threads(4)
            self.affect = DesktopAffect(self.assets / 'EmotionWeights', self.assets / 'EmotionEncoders')
        return self.affect.predict(request['turn'])

    def face(self, request):
        """YuNet detects and aligns a single face; MobileFaceNet scores its expression."""
        import numpy as np
        from PIL import Image
        frames = request['frames']
        if not isinstance(frames, list) or not 3 <= len(frames) <= 8:
            raise ValueError('Expected three to eight aligned frames.')
        if self.face_session is None:
            sys.path.append(str(self.assets / 'EnglishTTS' / 'runtime'))
            import onnxruntime as ort
            ort.disable_telemetry_events()
            options = ort.SessionOptions()
            options.intra_op_num_threads = 2
            options.inter_op_num_threads = 1
            self.face_session = ort.InferenceSession(str(self.assets / 'FaceModel' / 'face.onnx'),
                                                     sess_options=options, providers=['CPUExecutionProvider'])
        if self.face_detector is None:
            sys.path.append(str(self.assets / 'FaceModel' / 'runtime'))
        import cv2
        if self.face_detector is None:
            self.face_detector = cv2.FaceDetectorYN.create(str(self.assets / 'FaceModel' / 'yunet.onnx'), '',
                                                          (384, 288), 0.86, 0.30, 32)
        target = np.asarray([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                             [41.5493, 92.3655], [70.7299, 92.2041]], dtype=np.float32)
        votes = []
        for frame in frames:
            raw = base64.b64decode(frame, validate=True)
            if len(raw) > 200_000:
                raise ValueError('Face frame too large.')
            with Image.open(io.BytesIO(raw)) as image:
                if image.format != 'JPEG' or not all(64 <= n <= 640 for n in image.size):
                    raise ValueError('Invalid camera frame.')
                rgb = np.asarray(image.convert('RGB'))
            height, width = rgb.shape[:2]
            bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
            self.face_detector.setInputSize((width, height))
            _, detections = self.face_detector.detect(bgr)
            if detections is None or len(detections) != 1:
                continue
            x, y, w, h = detections[0, :4]
            if w < width * 0.12 or h < height * 0.14 or w < 32 or h < 34:
                continue
            if x < -w * 0.1 or y < -h * 0.16 or x + w > width + w * 0.1 or y + h > height + h * 0.16:
                continue
            landmarks = detections[0, 4:14].reshape((5, 2))
            if float(np.linalg.norm(landmarks[0] - landmarks[1])) < 13:
                continue
            aligned, _ = cv2.estimateAffinePartial2D(landmarks, target, method=cv2.LMEDS)
            if aligned is None or not np.isfinite(aligned).all():
                continue
            rgb = cv2.warpAffine(rgb, aligned, (112, 112), flags=cv2.INTER_LINEAR).astype(np.float32)
            tensor = np.ascontiguousarray((rgb.transpose(2, 0, 1)[None] / 127.5) - 1)
            values = self.face_session.run(None, {self.face_session.get_inputs()[0].name: tensor})[0].reshape(-1)
            if values.size != 7 or not np.isfinite(values).all():
                raise ValueError('Invalid expression scores.')
            if np.any(values < 0) or not np.isclose(values.sum(), 1.0, atol=0.001):
                values = np.exp(values - values.max())
                values /= values.sum()
            votes.append(values)
        if len(votes) < 3:
            return {'label': 'unavailable', 'score': 0.0, 'agreement': 0, 'frames': len(frames)}
        scores = np.stack(votes)
        mode = int(np.argmax(scores.mean(axis=0)))
        labels = ('angry', 'disgust', 'fearful', 'happy', 'neutral', 'sad', 'surprised')
        return {'label': labels[mode], 'score': float(scores[:, mode].mean()),
                'agreement': int((scores.argmax(axis=1) == mode).sum()), 'frames': len(frames)}

    def speak(self, request):
        voices = {'heart': ('af_heart', 'en-us'), 'emma': ('bf_emma', 'en-gb')}
        style, locale = voices[request['voice']]
        text = request['text'].strip()[:550]
        speed = float(request.get('speed', 1.0))
        if not text or not math.isfinite(speed) or not 0.85 <= speed <= 1.1:
            raise ValueError('Invalid speech request.')
        if self.tts is None:
            module = self.assets / 'EnglishTTS'
            sys.path.append(str(module / 'runtime'))
            import onnxruntime
            from kokoro_onnx import Kokoro
            onnxruntime.disable_telemetry_events()
            options = onnxruntime.SessionOptions()
            options.intra_op_num_threads = 3
            options.inter_op_num_threads = 1
            session = onnxruntime.InferenceSession(str(module / 'model.onnx'), sess_options=options,
                                                   providers=['CPUExecutionProvider'])
            self.tts = Kokoro.from_session(session, str(module / 'voices.npz'))
        import numpy as np
        samples, rate = self.tts.create(text, voice=style, speed=speed, lang=locale)
        samples = np.asarray(samples).ravel()[:24_000 * 45]
        if rate != 24_000 or samples.size == 0 or not np.isfinite(samples).all():
            raise ValueError('Invalid speech output.')
        pcm = (np.clip(samples, -1.0, 1.0) * 32767).astype('<i2')
        output = io.BytesIO()
        with wave.open(output, 'wb') as file:
            file.setnchannels(1)
            file.setsampwidth(2)
            file.setframerate(rate)
            file.writeframes(pcm.tobytes())
        return {'wave': base64.b64encode(output.getvalue()).decode('ascii')}

    def completion(self, request):
        messages = request['messages'][-13:]
        sections = []
        for message in messages:
            role = message['role']
            if role not in {'system', 'user', 'assistant'}:
                raise ValueError('Invalid message role.')
            limit = 4000 if role == 'system' else 1000
            content = message['content'][:limit].replace('<|', '< |')
            sections.append(f'<|im_start|>{role}\n{content}<|im_end|>\n')
        prompt = ''.join(sections) + '<|im_start|>assistant\n'
        # The llama CLI reads the prompt through a pipe: no socket, file, or command-line transcript.
        argv = [
            str(self.assets / 'ChatEngine/llama-completion'),
            '--model', str(self.assets / 'ChatModel/qwen2.5-1.5b-instruct-q4_k_m.gguf'),
            '--file', '/dev/stdin', '--ctx-size', '6144', '--n-predict', '192', '--threads', '4',
            '--device', 'none', '--n-gpu-layers', '0', '--offline', '--no-display-prompt',
            # Each turn spawns a short-lived process; avoid a redundant empty inference.
            '--no-warmup', '--no-conversation', '--temp', '0.55',
        ]
        return argv, prompt.encode()

    def chat(self, request):
        argv, prompt = self.completion(request)
        result = subprocess.run(argv, input=prompt, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                timeout=57, check=True)
        text = result.stdout.decode('utf-8', errors='replace').removesuffix('\n').strip()
        text = text.removesuffix('[end of text]').split('<|im_end|>', 1)[0].strip()
        if not text:
            raise ValueError('Empty reply.')
        return {'text': text[:1500]}

    def stream_chat(self, request, emit):
        argv, prompt = self.completion(request)
        # Feed stdin on a helper thread so a full pipe cannot block the stdout reader.
        import threading
        decoder = codecs.getincrementaldecoder('utf-8')(errors='replace')
        pending, sent = '', 0

        def send_piece(piece):
            nonlocal sent
            piece = piece.strip()[:1500 - sent]
            if piece:
                emit({'piece': piece})
                sent += len(piece)

        with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
            def feed():
                try:
                    with child.stdin:
                        child.stdin.write(prompt)
                except OSError:
                    pass

            threading.Thread(target=feed, daemon=True).start()
            deadline = time.monotonic() + 60
            try:
                with selectors.DefaultSelector() as readable:
                    readable.register(child.stdout, selectors.EVENT_READ)
                    while True:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0 or not readable.select(remaining):
                            raise TimeoutError('Chat did not finish.')
                        data = os.read(child.stdout.fileno(), 512)
                        pending += decoder.decode(data, final=not data)
                        stop = re.search(r'\[end of text\]|<\|im_end\|>', pending)
                        if stop:
                            send_piece(pending[:stop.start()])
                            break
                        while sent < 1500:
                            boundary = re.search(r'(?<!\b[A-Z])(?<!\bMr)(?<!\bMs)(?<!\bDr)[.!?]["’”)]*(?=\s)|\n(?=\S)', pending.lstrip())
                            if boundary:
                                pending = pending.lstrip()
                                cut = boundary.end()
                            elif len(pending) > 185:
                                cut = pending.rfind(' ', 80, 160)
                                if cut < 0:
                                    cut = 160
                            else:
                                break
                            send_piece(pending[:cut])
                            pending = pending[cut:]
                        if not data:
                            send_piece(pending)
                            break
                if child.wait(timeout=max(0.1, deadline - time.monotonic())) != 0 or sent == 0:
                    raise RuntimeError('Empty or failed response.')
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
        emit({'done': True})


def main():
    def shutdown(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, shutdown)
    # Never load a remote model, even if a bundled asset is missing.
    os.environ.update(HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1', HF_HUB_DISABLE_TELEMETRY='1',
                      TOKENIZERS_PARALLELISM='false')
    worker = Worker(Path(sys.argv[1]).resolve())
    actions = {'transcribe': worker.transcribe, 'emotion': worker.emotion, 'face': worker.face,
               'chat': worker.chat, 'speak': worker.speak}
    for raw in iter(lambda: sys.stdin.buffer.readline(MAX_REQUEST + 1), b''):
        if len(raw) > MAX_REQUEST or not raw.endswith(b'\n'):
            break
        try:
            request = json.loads(raw)
            if request['kind'] == 'chat_stream':
                worker.stream_chat(request, lambda event: print(json.dumps(event), flush=True))
                continue
            result = actions[request['kind']](request)
            print(json.dumps(result, allow_nan=False), flush=True)
        except Exception:
            print('{"error":"local_inference_failed"}', flush=True)


if __name__ == '__main__':
    main()
