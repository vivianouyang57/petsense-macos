"""Deterministic raw-media preparation with per-chunk cache and failure records."""
import csv
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import time
import numpy as np
import torch
from .data_audit import json_file

FEATURE_VERSION = 'raw-r18-bert-logmel-v1'
BERT_ID = 'google-bert/bert-base-uncased'
RATE, SECONDS, N_FFT, HOP, N_MELS, FRAMES = 16000, 8, 512, 256, 64, 8
MEL_TIME = RATE*SECONDS//HOP+1
QUALITY_NAMES = ['brightness','log_blur_energy','decoded_frame_fraction','log_audio_rms',
                 'silence_fraction','audio_duration_fraction','token_fraction','text_present']

def run_bytes(args):
    result = subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=90)
    if result.returncode: raise RuntimeError(result.stderr.decode(errors='replace')[-600:])
    return result.stdout

def mel_filter():
    hz_to_mel = lambda hz:2595*np.log10(1+hz/700)
    mel_to_hz = lambda mel:700*(10**(mel/2595)-1)
    edges = mel_to_hz(np.linspace(hz_to_mel(0),hz_to_mel(RATE/2),N_MELS+2))
    frequency = np.linspace(0,RATE/2,N_FFT//2+1)
    filters = []
    for low,mid,high in zip(edges[:-2],edges[1:-1],edges[2:]):
        filters.append(np.maximum(0,np.minimum((frequency-low)/(mid-low),(high-frequency)/(high-mid))))
    return torch.tensor(np.stack(filters),dtype=torch.float32)

MEL_FILTER = mel_filter()

def audio_mel(path):
    raw = run_bytes(['ffmpeg','-v','error','-i',str(path),'-t',str(SECONDS),'-vn','-ac','1',
                     '-ar',str(RATE),'-f','f32le','pipe:1'])
    return waveform_mel(np.frombuffer(raw,dtype='<f4').copy())

def waveform_mel(waveform):
    if len(waveform)<160 or not np.isfinite(waveform).all(): raise ValueError('No usable waveform.')
    waveform = waveform[:RATE*SECONDS]
    rms = float(np.sqrt(np.mean(waveform**2)))
    quality = [float(np.log1p(rms)),float(np.mean(np.abs(waveform)<.01)),len(waveform)/(RATE*SECONDS)]
    padded = np.pad(waveform,(0,RATE*SECONDS-len(waveform)))
    spec = torch.stft(torch.from_numpy(padded),N_FFT,hop_length=HOP,win_length=400,
        window=torch.hann_window(400),center=True,return_complex=True).abs().square()
    mel = torch.log10((MEL_FILTER@spec).clamp_min(1e-6))
    assert mel.shape==(N_MELS,MEL_TIME)
    return mel.numpy().astype(np.float16),quality

def video_frames(path):
    info = json.loads(run_bytes(['ffprobe','-v','error','-show_entries','format=duration',
                                 '-of','json',str(path)]).decode())
    duration = float(info['format']['duration'])
    if not np.isfinite(duration) or duration<=0: raise ValueError('Invalid decoded duration.')
    fps = FRAMES/max(duration,.01)
    raw = run_bytes(['ffmpeg','-v','error','-i',str(path),'-vf',
        f'fps={fps},scale=256:256:force_original_aspect_ratio=increase,crop=256:256',
        '-frames:v',str(FRAMES),'-pix_fmt','rgb24','-f','rawvideo','pipe:1'])
    size = 256*256*3
    if not raw or len(raw)%size: raise ValueError('No complete video frames.')
    frames = np.frombuffer(raw,dtype=np.uint8).reshape(-1,256,256,3).copy()
    return frames, frame_quality(frames)

def frame_quality(frames):
    grey = frames.astype(np.float32).mean(-1)/255
    lap = -4*grey[:,1:-1,1:-1]+grey[:,2:,1:-1]+grey[:,:-2,1:-1]+grey[:,1:-1,2:]+grey[:,1:-1,:-2]
    return [float(grey.mean()),float(np.log1p(255**2*lap.var())),len(frames)/FRAMES]

def manifest_rows(data_root):
    with (Path(data_root)/'reports/utterance_manifest.csv').open(newline='',encoding='utf-8') as f:
        return list(csv.DictReader(f))

def feature_settings(root):
    path = Path(root)/'features/encoder_revision.json'
    if path.exists(): return json.loads(path.read_text())
    from huggingface_hub import model_info
    settings = {'version':FEATURE_VERSION,'bert':BERT_ID,'bert_revision':model_info(BERT_ID).sha,
        'video':'ResNet18_Weights.IMAGENET1K_V1','frames':FRAMES,'sample_rate':RATE,
        'audio_seconds':SECONDS,'n_fft':N_FFT,'hop':HOP,'n_mels':N_MELS,
        'manifest_sha256':hashlib.sha256((Path(root)/'data/reports/utterance_manifest.csv').read_bytes()).hexdigest()}
    json_file(path,settings)
    return settings

def prepare_features(root, media_root, device, chunk_size=64):
    for binary in ('ffmpeg','ffprobe'):
        if not shutil.which(binary): raise RuntimeError(binary+' is required; Colab normally supplies it.')
    root,media_root = Path(root),Path(media_root)
    settings = feature_settings(root)
    expected_manifest = hashlib.sha256((root/'data/reports/utterance_manifest.csv').read_bytes()).hexdigest()
    if settings['manifest_sha256']!=expected_manifest or settings['version']!=FEATURE_VERSION:
        raise ValueError('Feature settings changed. Use a new feature folder/version rather than mixing caches.')
    fingerprint = hashlib.sha256(json.dumps(settings,sort_keys=True).encode()).hexdigest()[:16]
    folder = root/'features'/fingerprint; folder.mkdir(parents=True,exist_ok=True)
    rows = manifest_rows(root/'data')
    chunks = [rows[start:start+chunk_size] for start in range(0,len(rows),chunk_size)]
    if (folder/'complete.json').exists():
        done = json.loads((folder/'complete.json').read_text())
        if done['chunks']==len(chunks) and all((folder/f'chunk_{i:04d}.npz').exists() for i in range(len(chunks))):
            print('All frozen features/log-Mel inputs are cached:',folder); return folder
    from torchvision.models import resnet18,ResNet18_Weights
    from transformers import AutoModel,AutoTokenizer
    from tqdm.auto import tqdm
    visual = resnet18(weights=ResNet18_Weights.IMAGENET1K_V1)
    visual.fc = torch.nn.Identity(); visual.eval().requires_grad_(False).to(device)
    transform = ResNet18_Weights.IMAGENET1K_V1.transforms()
    tokenizer = AutoTokenizer.from_pretrained(BERT_ID,revision=settings['bert_revision'])
    text_model = AutoModel.from_pretrained(BERT_ID,revision=settings['bert_revision'],use_safetensors=True)
    text_model.eval().requires_grad_(False).to(device)
    for i,group in enumerate(tqdm(chunks,desc='Feature chunks (saved independently)')):
        path = folder/f'chunk_{i:04d}.npz'; meta = path.with_suffix('.json')
        if path.exists() and meta.exists():
            with np.load(path) as old:
                if list(old['uid'])==[r['uid'] for r in group]: continue
            raise ValueError('Chunk IDs differ: '+str(path))
        start = time.perf_counter(); errors = []
        tokens = tokenizer([r['text'] for r in group],padding=True,truncation=True,max_length=128,return_tensors='pt')
        token_fraction = tokens['attention_mask'].sum(1).numpy()/128
        with torch.no_grad():
            text_features = text_model(**{k:v.to(device) for k,v in tokens.items()}).last_hidden_state[:,0].float().cpu().numpy()
        videos, mels, quality, available = [],[],[],[]
        for j,row in enumerate(group):
            q = np.zeros(8,dtype=np.float32); mask = np.array([bool(row['text'].strip()),False,False])
            video = np.zeros(512,dtype=np.float32); mel = np.zeros((N_MELS,MEL_TIME),dtype=np.float16)
            clip = media_root/row['split']/row['expected_video']
            if clip.exists():
                try:
                    frames,q[:3] = video_frames(clip)
                    with torch.no_grad():
                        tensor = torch.from_numpy(frames).permute(0,3,1,2)
                        video = visual(transform(tensor).to(device)).mean(0).float().cpu().numpy()
                    mask[2] = True
                except Exception as error: errors.append({'uid':row['uid'],'modality':'video','error':str(error)[:600]})
                try: mel,q[3:6] = audio_mel(clip); mask[1] = True
                except Exception as error: errors.append({'uid':row['uid'],'modality':'audio','error':str(error)[:600]})
            else: errors.append({'uid':row['uid'],'modality':'both','error':'missing media file'})
            q[6:] = token_fraction[j],mask[0]
            videos.append(video); mels.append(mel); quality.append(q); available.append(mask)
        arrays = dict(uid=np.asarray([r['uid'] for r in group]),split=np.asarray([r['split'] for r in group]),
            group=np.asarray([r['dialogue_group'] for r in group]),labels=np.asarray([int(r['label_id']) for r in group]),
            text=text_features,video=np.asarray(videos),mel=np.asarray(mels),
            quality=np.asarray(quality),available=np.asarray(available,dtype=bool))
        if not all(np.isfinite(arrays[k]).all() for k in ('text','video','mel','quality')):
            raise FloatingPointError('Non-finite preprocessing output.')
        tmp = path.with_suffix('.partial.npz'); np.savez(tmp,**arrays); tmp.replace(path)
        json_file(meta,{'seconds':time.perf_counter()-start,'rows':len(group),'errors':errors})
    json_file(folder/'complete.json',{'settings':settings,'chunks':len(chunks),'rows':len(rows),
        'seconds':sum(json.loads((folder/f'chunk_{i:04d}.json').read_text())['seconds'] for i in range(len(chunks)))})
    del visual,text_model
    if device.type=='cuda': torch.cuda.empty_cache()
    return folder
