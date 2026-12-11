"""Local-only virtual pet demo using a saved PetSense checkpoint and cached inputs."""
import argparse
import csv
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import shutil
import tarfile
import threading
import time
from urllib.parse import parse_qs, urlsplit
import numpy as np
from .personalisation import clean_profile

LABELS = ['anger', 'disgust', 'fear', 'joy', 'neutral', 'sadness', 'surprise']
REPLIES = {
    'anger': ('calm', 'I will stay calm and give you some space.'),
    'disgust': ('curious', 'Would you like to do something else?'),
    'fear': ('comfort', 'I am here. Shall we pause?'),
    'joy': ('happy', 'That sounds fun!'),
    'neutral': ('listening', 'I am listening.'),
    'sadness': ('comfort', 'Would some quiet company help?'),
    'surprise': ('surprised', 'Oh! What happened?'),
}


def pet_response(label, confidence, threshold):
    accepted = float(confidence) >= float(threshold)
    mood, reply = REPLIES[label] if accepted else (
        'curious', 'I am not sure how you feel. Would you like to tell me?')
    return {'accepted': accepted, 'pet_mood': mood, 'reply': reply}


def normalise_sample(chunk, index, scale):
    """Match the completed training loader, reading just one 64-row feature chunk."""
    result = {}
    for name in ('text', 'video'):
        vector = chunk[name][index].astype(np.float32)
        result[name] = (vector / np.maximum(np.linalg.norm(vector), 1e-8))[None].astype(np.float32)
    result['mel'] = (((chunk['mel'][index].astype(np.float32) - scale['mel_mean']) /
                     scale['mel_std']).astype(np.float32))[None, None]
    quality = ((chunk['quality'][index] - np.asarray(scale['quality_mean'], dtype=np.float32)) /
               np.asarray(scale['quality_std'], dtype=np.float32)).clip(-8, 8).astype(np.float32)
    result['quality'] = quality[None]
    result['available'] = chunk['available'][index][None].astype(bool)
    for name in ('text', 'video', 'mel', 'quality'):
        if not np.isfinite(result[name]).all(): raise ValueError('Non-finite cached input: ' + name)
    return result


def read_sample(folder, uid, ordinal, scale):
    number = ordinal // 64
    with np.load(Path(folder) / f'chunk_{number:04d}.npz', allow_pickle=False) as chunk:
        indices = np.flatnonzero(chunk['uid'] == uid)
        if len(indices) != 1: raise ValueError('Cached feature and utterance IDs do not match.')
        return normalise_sample(chunk, int(indices[0]), scale)


class DemoBackend:
    def __init__(self, root, media_root=None, preview=False, seed=42, camera_only=False):
        self.root = Path(root)
        self.media_roots = [self.root / 'demo_media']
        if media_root: self.media_roots.append(Path(media_root))
        self.preview, self.seed = preview, seed
        self.camera_only = camera_only
        self.lock = threading.Lock()
        self.restore_lock = threading.Lock()
        self.restore_state = {'state': 'idle', 'message': 'Source clips are loaded from your existing archive.'}
        manifest = []
        if not camera_only:
            with (self.root / 'data/reports/utterance_manifest.csv').open(newline='', encoding='utf-8') as stream:
                manifest = list(csv.DictReader(stream))
        self.ordinal = {r['uid']: i for i, r in enumerate(manifest)}
        self.rows = {r['uid']: r for r in manifest if r['split'] == 'test'}
        if not camera_only and len(self.rows) != 2610:
            raise ValueError('Expected the official 2,610 test utterances.')
        # Two examples per class, chosen by release order without inspecting predictions.
        self.featured = []
        for label in LABELS:
            self.featured.extend([uid for uid, r in self.rows.items() if r['emotion'] == label][:2])
        self.device_name = 'Preview'
        self.model = None
        self.live_engine = None
        self.live_state = {'state':'idle','message':'Live mode is not loaded.'}
        self.live_lock = threading.Lock()
        self.live_jobs = {}
        if not preview: self._load_checkpoint()

    def _load_checkpoint(self):
        import torch
        from .models import PetSense, MODEL_VERSION
        pointer = json.loads((self.root / 'features/active_features.json').read_text())
        self.feature_folder = self.root / 'features' / pointer['folder']
        if not (self.feature_folder / 'complete.json').exists(): raise RuntimeError('Prepared feature cache is incomplete.')
        matches = []
        for path in sorted((self.root / 'experiments').glob('*/config.json')):
            config = json.loads(path.read_text())
            if (config.get('method') == 'gated' and config.get('seed') == self.seed
                    and config.get('version') == MODEL_VERSION
                    and config.get('features') == self.feature_folder.name
                    and (path.parent / 'done.json').exists()):
                matches.append((path.parent, config))
        if len(matches) != 1:
            raise RuntimeError(f'Expected one completed gated seed {self.seed} checkpoint; found {len(matches)}.')
        self.folder, self.config = matches[0]
        self.done = json.loads((self.folder / 'done.json').read_text())
        self.device = torch.device('cuda' if torch.cuda.is_available() else 'cpu')
        self.device_name = torch.cuda.get_device_name() if self.device.type == 'cuda' else 'CPU'
        self.model = PetSense('gated', dim=self.config['dim'], dropout=self.config['dropout'],
                              modality_dropout=self.config['modality_dropout']).to(self.device)
        self.model.load_state_dict(torch.load(self.folder / 'best.pt', map_location=self.device, weights_only=True))
        self.model.eval()

    def video_path(self, uid):
        if uid not in self.rows: raise KeyError('Unknown test utterance.')
        name = self.rows[uid]['expected_video']
        for root in self.media_roots:
            candidate = root / 'test' / name
            if candidate.is_file() and candidate.stat().st_size: return candidate
        return None

    def examples(self):
        return {'examples': [{'uid': uid, 'text': r['text'], 'video_available': self.video_path(uid) is not None,
                              'featured': uid in self.featured} for uid, r in self.rows.items()],
                'mode': 'interface preview' if self.preview else
                        ('camera companion' if self.camera_only else 'checkpoint inference'),
                'device': self.device_name, 'checkpoint': f'gated · seed {self.seed}',
                'featured_count': len(self.featured), 'restore': self.restore_state,
                'threshold': None if self.preview else self.done['review_threshold_from_dev']}

    def infer(self, uid, missing=None):
        if uid not in self.rows: raise KeyError('Choose an utterance from the official test split.')
        if self.preview: raise RuntimeError('Connect the saved Drive project in Colab to run its model.')
        if missing not in (None, 'text', 'audio', 'video'): raise ValueError('Unknown missing-input condition.')
        import torch
        from .training import probabilities
        with self.lock, torch.no_grad():
            arrays = read_sample(self.feature_folder, uid, self.ordinal[uid], self.done['quality_normalisation'])
            if missing: arrays['available'][:, ['text', 'audio', 'video'].index(missing)] = False
            batch = {key: torch.from_numpy(value).to(self.device) for key, value in arrays.items()}
            logits, gates = self.model(batch, True)
            if not torch.isfinite(logits).all(): raise FloatingPointError('Non-finite model output.')
            probability = probabilities(logits.cpu().numpy(), self.done['temperature_from_dev'])[0]
            label = LABELS[int(probability.argmax())]
            response = pet_response(label, probability.max(), self.done['review_threshold_from_dev'])
            if not arrays['available'].any():
                response = {'accepted': False, 'pet_mood': 'curious',
                            'reply': 'I did not receive a usable input. Shall we try again?'}
            row = self.rows[uid]
            return {'uid': uid, 'text': row['text'], 'true_label': row['emotion'], 'prediction': label,
                    'confidence': float(probability.max()), 'probabilities': dict(zip(LABELS, map(float, probability))),
                    'gates': dict(zip(['text', 'audio', 'video'], map(float, gates[0].cpu().numpy()))),
                    'available': dict(zip(['text', 'audio', 'video'], map(bool, arrays['available'][0]))),
                    'threshold': self.done['review_threshold_from_dev'], 'missing': missing, **response,
                    'source': 'saved checkpoint on cached raw-input features', 'checkpoint': self.folder.name,
                    'video_available': self.video_path(uid) is not None}

    def restore_videos(self):
        if self.preview: raise RuntimeError('Source videos are restored in the connected Colab project.')
        if not self.restore_lock.acquire(blocking=False): return self.restore_state
        self.restore_state = {'state': 'reading', 'message': 'Reading the existing raw archive. No download or training.'}
        def run():
            try:
                from .media import obtain_archive
                archive = obtain_archive(self.root, allow_download=False)
                wanted = {self.rows[uid]['expected_video'] for uid in self.featured if self.video_path(uid) is None}
                count = restore_selected_clips(archive, self.root / 'demo_media/test', wanted)
                ready = sum(self.video_path(uid) is not None for uid in self.featured)
                self.restore_state = {'state': 'ready' if ready == len(self.featured) else 'partial',
                                      'message': f'{ready}/{len(self.featured)} selected clips ready. {count} clips restored.'}
            except Exception as error:
                self.restore_state = {'state': 'error', 'message': str(error)}
            finally: self.restore_lock.release()
        threading.Thread(target=run, daemon=True).start()
        return self.restore_state

    def prepare_live(self):
        if self.preview: raise RuntimeError('Connect the saved Drive model before enabling live mode.')
        if not self.live_lock.acquire(blocking=False): return self.live_state
        if self.live_engine and self.live_engine.loaded:
            self.live_lock.release();return self.live_state
        self.live_state={'state':'loading','message':'Loading live models. First use may download model weights.'}
        def run():
            try:
                from .live import LiveEngine
                with self.lock:
                    engine=LiveEngine(self)
                    engine.load(lambda msg:self.live_state.update(message=msg))
                    self.live_engine=engine
                self.live_state={'state':'ready','message':'Live emotion model, English ASR and local chat are ready.'}
            except Exception as error:
                self.live_state={'state':'error','message':str(error)}
            finally:self.live_lock.release()
        threading.Thread(target=run,daemon=True).start()
        return self.live_state

    def start_live(self, recording=None, typed_text='', history=None, profile=None,
                   use_video=True):
        from .live import clean_history
        history=clean_history(history or [])
        profile=clean_profile(profile)
        if not isinstance(use_video, bool): raise ValueError('Expected a boolean video setting.')
        if not isinstance(typed_text,str) or len(typed_text)>2000: raise ValueError('Message exceeds 2,000 characters.')
        if recording and not (recording.startswith(b'\x1aE\xdf\xa3') or recording[4:8]==b'ftyp'):
            raise ValueError('Expected a browser WebM or MP4 recording.')
        if not recording and not typed_text.strip(): raise ValueError('Record a camera turn or type a message.')
        if not self.live_engine or not self.live_engine.loaded: raise RuntimeError('Enable live mode and wait for the models to finish loading.')
        if not self.live_lock.acquire(blocking=False): raise RuntimeError('A live turn is already running.')
        # Keep only recent job status in RAM. Raw recordings never go into the Drive cache.
        self.live_jobs={k:v for k,v in self.live_jobs.items() if time.time()-v['created']<600}
        job=secrets.token_urlsafe(12)
        self.live_jobs[job]={'state':'running','message':'Reading your input','created':time.time()}
        def run():
            try:
                with self.lock:
                    result=self.live_engine.turn(recording,typed_text,history,
                        lambda msg:self.live_jobs[job].update(message=msg),
                        profile=profile,use_video=use_video)
                self.live_jobs[job].update(state='done',result=result,message='Ready')
            except Exception as error:self.live_jobs[job].update(state='error',message=str(error))
            finally:self.live_lock.release()
        threading.Thread(target=run,daemon=True).start()
        return {'job':job}


def restore_selected_clips(archive, destination, wanted):
    """Scan the existing tar safely; save only selected test clips, never reprepare features."""
    from .media import infer_split
    destination = Path(destination)
    destination.mkdir(parents=True, exist_ok=True)
    wanted = set(wanted)
    if not wanted: return 0
    if any(not re.fullmatch(r'dia\d+_utt\d+\.mp4', name) for name in wanted):
        raise ValueError('Unexpected requested clip name.')
    found = set()
    class ClipsReady(Exception): pass
    def visit(handle, inherited=None, depth=0):
        if depth > 3: raise ValueError('Unexpected archive nesting depth.')
        for member in handle:
            if not member.isfile(): continue
            split = infer_split(member.name, inherited)
            name = Path(member.name).name
            if name.lower().endswith(('.tar.gz', '.tgz', '.tar')) and split not in ('train', 'dev'):
                with handle.extractfile(member) as stream, tarfile.open(fileobj=stream, mode='r|*') as nested:
                    visit(nested, split, depth + 1)
            elif split == 'test' and name in wanted:
                if member.size > 50 * 1024**2: raise ValueError('Unexpectedly large demo clip.')
                if name in found: raise ValueError('Duplicate requested clip in archive.')
                temporary = destination / (name + '.partial')
                with handle.extractfile(member) as stream, temporary.open('wb') as output:
                    shutil.copyfileobj(stream, output, 1024 * 1024)
                if temporary.stat().st_size != member.size: raise OSError('Incomplete selected video.')
                temporary.replace(destination / name)
                found.add(name)
                if found == wanted: raise ClipsReady()
    try:
        with Path(archive).open('rb') as raw, tarfile.open(fileobj=raw, mode='r|*') as handle: visit(handle)
    except ClipsReady: pass
    return len(found)


def make_handler(backend, web_root, token):
    web_root = Path(web_root).resolve()
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args): pass
        def authorised(self):
            query = parse_qs(urlsplit(self.path).query)
            supplied = self.headers.get('X-PetSense-Token') or query.get('token', [''])[0]
            return secrets.compare_digest(supplied, token)
        def json_response(self, value, status=200):
            content = json.dumps(value, allow_nan=False).encode()
            self.send_response(status); self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Cache-Control', 'no-store'); self.send_header('Content-Length', str(len(content)))
            self.end_headers(); self.wfile.write(content)
        def do_GET(self):
            path = urlsplit(self.path).path
            if path.startswith('/api/') and not self.authorised():
                self.json_response({'error': 'Open the private demo link from your notebook.'}, 403); return
            try:
                if path == '/api/examples': self.json_response(backend.examples()); return
                if path == '/api/status': self.json_response(backend.restore_state); return
                if path == '/api/live/status': self.json_response(backend.live_state); return
                if path.startswith('/api/live/job/'):
                    job=path.removeprefix('/api/live/job/')
                    if job not in backend.live_jobs: raise ValueError('Unknown or expired live turn.')
                    self.json_response(backend.live_jobs[job]);return
                if path.startswith('/api/video/'):
                    uid = path.removeprefix('/api/video/')
                    file = backend.video_path(uid)
                    if file is None: self.json_response({'error': 'Source clip is not loaded yet.'}, 404); return
                    self.send_file(file, 'video/mp4'); return
                relative = 'index.html' if path == '/' else path.lstrip('/')
                allowed = {'index.html','app.js','app.css','studio.css','pet3d.js','LICENSE.txt',
                           'vendor/petParts.js','vendor/components/petAvatar.js'}
                if relative not in allowed:
                    self.json_response({'error': 'Not found.'}, 404); return
                file = (web_root / relative).resolve()
                if not file.is_relative_to(web_root) or not file.is_file():
                    self.json_response({'error': 'Not found.'}, 404); return
                suffix = file.suffix
                mime = {'.html':'text/html; charset=utf-8', '.js':'text/javascript; charset=utf-8',
                        '.css':'text/css; charset=utf-8', '.txt':'text/plain; charset=utf-8'}.get(suffix)
                if not mime: self.json_response({'error':'Not found.'},404); return
                self.send_file(file, mime)
            except (KeyError, ValueError) as error: self.json_response({'error':str(error)},400)
        def send_file(self, file, mime):
            size = file.stat().st_size
            start, end, status = 0, size - 1, 200
            requested = self.headers.get('Range')
            if requested:
                match = re.fullmatch(r'bytes=(\d+)-(\d*)', requested)
                if not match:
                    self.send_error(416); return
                start = int(match[1]); end = min(int(match[2]) if match[2] else end, end)
                if start > end or start >= size: self.send_error(416); return
                status = 206
            self.send_response(status); self.send_header('Content-Type', mime)
            self.send_header('Content-Length', str(end - start + 1)); self.send_header('Accept-Ranges','bytes')
            self.send_header('Cache-Control','no-store'); self.send_header('X-Content-Type-Options','nosniff')
            if status == 206: self.send_header('Content-Range',f'bytes {start}-{end}/{size}')
            self.end_headers()
            with file.open('rb') as stream:
                stream.seek(start); remaining = end - start + 1
                while remaining:
                    block = stream.read(min(1024*1024,remaining))
                    if not block: break
                    self.wfile.write(block); remaining -= len(block)
        def do_POST(self):
            if not self.authorised(): self.json_response({'error':'Invalid demo token.'},403); return
            try:
                path = urlsplit(self.path).path
                length = int(self.headers.get('Content-Length','0'))
                limit=24*1024**2 if path=='/api/live/record' else 24576
                if length < 0 or length > limit: raise ValueError('Request is too large.')
                raw=self.rfile.read(length)
                if len(raw)!=length: raise ValueError('Incomplete request.')
                if path == '/api/live/record':
                    if len(raw)<5: raise ValueError('Empty recording.')
                    offset=int.from_bytes(raw[:4],'big')
                    if offset>24576 or offset+4>=len(raw): raise ValueError('Invalid recording metadata.')
                    meta=json.loads(raw[4:4+offset])
                    self.json_response(backend.start_live(raw[4+offset:],meta.get('text',''),
                        meta.get('history',[]),meta.get('profile'),meta.get('use_video',True)));return
                data = json.loads(raw or b'{}')
                if path == '/api/predict': self.json_response(backend.infer(data['uid'],data.get('missing')))
                elif path == '/api/restore': self.json_response(backend.restore_videos())
                elif path == '/api/live/prepare': self.json_response(backend.prepare_live())
                elif path == '/api/live/chat': self.json_response(backend.start_live(
                    typed_text=data.get('text',''),history=data.get('history',[]),profile=data.get('profile')))
                else: self.json_response({'error':'Not found.'},404)
            except (KeyError, ValueError) as error: self.json_response({'error':str(error)},400)
            except Exception as error: self.json_response({'error':str(error)},503)
    return Handler


def launch_demo(root, web_root, media_root=None, preview=False, port=8765, camera_only=False):
    backend = DemoBackend(root, media_root, preview, camera_only=camera_only)
    token = secrets.token_urlsafe(24)
    server = ThreadingHTTPServer(('127.0.0.1', port), make_handler(backend, web_root, token))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, backend, f'http://127.0.0.1:{server.server_port}/?token={token}'


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--web', type=Path, required=True)
    parser.add_argument('--media', type=Path)
    parser.add_argument('--preview', action='store_true')
    parser.add_argument('--camera-only', action='store_true',
                        help='Skip the MELD example browser; use only the saved camera model.')
    parser.add_argument('--port', type=int, default=8765)
    args = parser.parse_args()
    server, backend, url = launch_demo(args.root,args.web,args.media,args.preview,args.port,args.camera_only)
    print(url,flush=True)
    try: threading.Event().wait()
    except KeyboardInterrupt: server.shutdown()
