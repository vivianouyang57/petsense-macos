"""PetSense phase 1: audit official MELD annotations; no video download or training."""
from collections import Counter
import csv
import hashlib
import io
import json
from pathlib import Path
import re
import urllib.request

GITHUB_REVISION = 'e8cedf27b5d2877e198332c957127e16eb214afe'
LABELS = ['anger', 'disgust', 'fear', 'joy', 'neutral', 'sadness', 'surprise']
FILES = {'train': 'train_sent_emo.csv', 'dev': 'dev_sent_emo.csv', 'test': 'test_sent_emo.csv'}
EXPECTED = {'train': 9989, 'dev': 1109, 'test': 2610}

def get_bytes(url, limit=5_000_000):
    request = urllib.request.Request(url, headers={'User-Agent': 'PetSense-data-audit'})
    with urllib.request.urlopen(request, timeout=45) as response:
        value = response.read(limit + 1)
    if len(value) > limit: raise ValueError('Unexpectedly large metadata response: ' + url)
    return value

def timestamp(value):
    match = re.fullmatch(r'(\d+):(\d{2}):(\d{2})[,.](\d{1,3})', value.strip())
    if not match: return None
    hour, minute, second = map(int, match.group(1, 2, 3))
    if minute >= 60 or second >= 60: return None
    return 3600*hour + 60*minute + second + int(match.group(4).ljust(3, '0'))/1000

def atomic_text(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_text(text, encoding='utf-8'); temporary.replace(path)

def json_file(path, value):
    atomic_text(path, json.dumps(value, indent=2, ensure_ascii=False, allow_nan=False) + '\n')

def csv_file(path, rows, fieldnames):
    buffer = io.StringIO(newline='')
    writer = csv.DictWriter(buffer, fieldnames=fieldnames)
    writer.writeheader(); writer.writerows(rows)
    atomic_text(path, buffer.getvalue())

def audit(root, fetch=True):
    root = Path(root)
    annotations, reports = root/'annotations', root/'reports'
    annotations.mkdir(parents=True, exist_ok=True); reports.mkdir(parents=True, exist_ok=True)
    sources, summary, manifest, groups, anomalies = [], {}, [], {}, []
    required = {'Utterance', 'Speaker', 'Emotion', 'Dialogue_ID', 'Utterance_ID', 'StartTime', 'EndTime'}
    for split, filename in FILES.items():
        url = f'https://raw.githubusercontent.com/declare-lab/MELD/{GITHUB_REVISION}/data/MELD/{filename}'
        path = annotations / filename
        if not path.exists():
            if not fetch: raise FileNotFoundError(path)
            content = get_bytes(url)
            # Decode and validate before persisting: an HTML error is not a CSV.
            decoded = content.decode('utf-8-sig')
            if not required.issubset(csv.DictReader(io.StringIO(decoded)).fieldnames or []):
                raise ValueError('Unexpected annotation schema: ' + url)
            atomic_text(path, decoded)
        content = path.read_bytes()
        rows = list(csv.DictReader(io.StringIO(content.decode('utf-8-sig'))))
        assert len(rows) == EXPECTED[split], (split, len(rows))
        assert rows and required.issubset(rows[0]), split
        seen, counts = set(), Counter()
        for row in rows:
            dialogue, utterance = int(row['Dialogue_ID']), int(row['Utterance_ID'])
            key = dialogue, utterance
            if key in seen: raise ValueError(f'Duplicate utterance key: {split} {key}')
            seen.add(key)
            emotion = row['Emotion'].strip().lower()
            if emotion not in LABELS: raise ValueError('Unknown emotion: ' + emotion)
            counts[emotion] += 1
            start, end = timestamp(row['StartTime']), timestamp(row['EndTime'])
            duration = end-start if start is not None and end is not None else None
            uid = f'{split}_dia{dialogue}_utt{utterance}'
            if duration is None or duration <= 0:
                anomalies.append({'uid': uid, 'start': row['StartTime'], 'end': row['EndTime'],
                                  'issue': 'missing_or_nonpositive_metadata_duration'})
            if not row['Utterance'].strip():
                anomalies.append({'uid': uid, 'start': row['StartTime'], 'end': row['EndTime'],
                                  'issue': 'empty_text'})
            manifest.append({'uid': uid, 'split': split, 'dialogue_group': f'{split}_dia{dialogue}',
                'dialogue_id': dialogue, 'utterance_id': utterance, 'text': row['Utterance'],
                'speaker': row['Speaker'], 'emotion': emotion, 'label_id': LABELS.index(emotion),
                'expected_video': f'dia{dialogue}_utt{utterance}.mp4',
                'metadata_duration_seconds': '' if duration is None else round(duration, 3)})
        summary[split] = {'utterances': len(rows), 'dialogues': len({k[0] for k in seen}),
            'labels': {label: counts[label] for label in LABELS}}
        groups[split] = {row['Utterance'].strip().casefold() for row in rows}
        sources.append({'split': split, 'url': url, 'local_sha256': hashlib.sha256(content).hexdigest()})
    assert len(manifest) == 13708 and len({r['uid'] for r in manifest}) == 13708
    # Dialogue IDs restart in each split. A split-prefixed group is the safe local identifier.
    overlaps = {f'{a}_{b}': len(groups[a] & groups[b])
        for a,b in [('train','dev'),('train','test'),('dev','test')]}
    train_counts = summary['train']['labels']
    weights = [1 / train_counts[label]**0.5 for label in LABELS]
    average = sum(weights)/len(weights)
    weights = {label: value/average for label, value in zip(LABELS, weights)}
    majority = max(train_counts, key=train_counts.get)
    diagnostic = {}
    for split in ('dev','test'):
        size = summary[split]['utterances']; positives = summary[split]['labels'][majority]
        precision, recall = positives/size, 1.
        f1 = 2*precision*recall/(precision+recall)
        diagnostic[split] = {'prediction': majority, 'accuracy': precision,
                            'macro_f1': f1/len(LABELS), 'weighted_f1': f1*positives/size}
    result = {'github_revision': GITHUB_REVISION, 'total_utterances': len(manifest),
        'total_dialogues': sum(v['dialogues'] for v in summary.values()),
        'labels': LABELS, 'splits': summary, 'metadata_anomalies': len(anomalies),
        'identical_text_overlap_counts': overlaps,
        'overlap_note': 'Repeated short text is diagnostic, not proof of clip leakage; keep official splits.',
        'dialogue_id_note': 'Dialogue_ID is local to each split; group by split + Dialogue_ID.',
        'training_inverse_sqrt_class_weights': weights, 'majority_diagnostic': diagnostic,
        'sources': sources, 'media_downloaded': False, 'media_decoding_verified': False}
    csv_file(reports/'utterance_manifest.csv', manifest, list(manifest[0]))
    csv_file(reports/'metadata_anomalies.csv', anomalies, ['uid','start','end','issue'])
    counts = [{'emotion': label, **{s:summary[s]['labels'][label] for s in FILES}} for label in LABELS]
    csv_file(reports/'class_counts.csv', counts, ['emotion','train','dev','test'])
    json_file(reports/'data_audit.json', result)
    return result

def official_media_metadata(root):
    info = json.loads(get_bytes('https://huggingface.co/api/datasets/declare-lab/MELD').decode())
    revision = info['sha']
    tree_url = f'https://huggingface.co/api/datasets/declare-lab/MELD/tree/{revision}?recursive=true&limit=1000'
    tree = json.loads(get_bytes(tree_url).decode())
    media = next(item for item in tree if item.get('path') == 'MELD.Raw.tar.gz')
    result = {'repository': 'declare-lab/MELD', 'revision': revision,
        'filename': media['path'], 'bytes': media['size'], 'gib': media['size']/1024**3,
        'sha256': media['lfs']['oid'],
        'url': f'https://huggingface.co/datasets/declare-lab/MELD/resolve/{revision}/MELD.Raw.tar.gz',
        'downloaded': False,
        'source': 'https://github.com/declare-lab/MELD#download-the-data'}
    json_file(Path(root)/'reports/media_source.json', result)
    return result

if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', default='petsense/data')
    parser.add_argument('--offline', action='store_true')
    args = parser.parse_args()
    result = audit(args.root, fetch=not args.offline)
    print(json.dumps({k:result[k] for k in ['total_utterances','total_dialogues','splits','metadata_anomalies','majority_diagnostic']}, indent=2))
    if not args.offline:
        media = official_media_metadata(args.root)
        print(f"Official raw archive: {media['bytes']:,} bytes ({media['gib']:.2f} GiB). Not downloaded.")
