"""Test the exact relocated app assets without requesting camera or microphone access."""
import argparse
import base64
import io
import json
import math
from pathlib import Path
import struct
import subprocess
import wave

from PIL import Image


def audio(path, limit=7):
    with wave.open(str(path)) as sample:
        assert (sample.getnchannels(), sample.getsampwidth(), sample.getframerate()) == (1, 2, 16000)
        return sample.readframes(limit * 16000)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('app', type=Path)
    parser.add_argument('english', type=Path)
    parser.add_argument('--chinese', type=Path)
    parser.add_argument('--audio-only', action='store_true', help='Skip the local UNIX socket tests in restricted shells.')
    args = parser.parse_args()
    resources = args.app.resolve() / 'Contents/Resources'
    worker = subprocess.Popen([
        str(resources / 'Python/bin/python3'), '-I', '-B', '-c',
        "import runpy,sys; sys.path.insert(0,sys.argv.pop(1)); runpy.run_module('petsense_live_app.desktop_offline',run_name='__main__')",
        str(resources / 'EmotionSource'), str(resources),
    ], env={'PATH': '/usr/bin:/bin', 'LC_CTYPE': 'UTF-8', 'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1'},
        stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def ask(**body):
        worker.stdin.write(json.dumps(body).encode() + b'\n')
        worker.stdin.flush()
        line = worker.stdout.readline()
        assert line, 'The bundled worker closed unexpectedly.'
        result = json.loads(line)
        assert 'error' not in result, f"{body['kind']}: {result}"
        return result

    try:
        if not args.audio_only:
            for language, message, word in [('en', 'Reply with exactly the word sunshine.', 'sunshine'),
                                            ('zh', '请只回复：你好。', '你好')]:
                reply = ask(kind='chat', messages=[{'role': 'user', 'content': message}])['text']
                assert word in reply.lower(), (language, reply)
                print(f'{language} chat response verified.', flush=True)
        long_speech = audio(args.english, limit=24)
        assert len(long_speech) > 8 * 16000 * 2
        words = ask(kind='transcribe', language='en', pcm=base64.b64encode(long_speech).decode())['text']
        assert 'country' in words.lower(), words
        print('English speech transcription verified.', flush=True)
        if args.chinese:
            words = ask(kind='transcribe', language='zh', pcm=base64.b64encode(audio(args.chinese)).decode())['text']
            assert sum('\u4e00' <= character <= '\u9fff' for character in words) >= 6, words
            print('Mandarin speech transcription verified.', flush=True)
        if not args.audio_only:
            first = {'role': 'user', 'content': 'My cat is named Clover.'}
            reply = ask(kind='chat', messages=[first])['text']
            following = ask(kind='chat', messages=[first, {'role': 'assistant', 'content': reply},
                                                    {'role': 'user', 'content': 'What is my cat named?'}])['text']
            assert 'clover' in following.lower(), following
            print('A follow-up reply used context from the preceding turn.', flush=True)
        speech = long_speech[:8 * 16000 * 2]
        frame = io.BytesIO()
        Image.new('RGB', (256, 256), '#c3b3a2').save(frame, 'JPEG')
        pcm_float = struct.pack(f'<{len(speech) // 2}f', *(v[0] / 32768 for v in struct.iter_unpack('<h', speech)))
        turn = {'text': 'I had a good day.', 'audio': {'rate': 16000, 'samples': base64.b64encode(pcm_float).decode()},
                'frames': [base64.b64encode(frame.getvalue()).decode()]}
        result = ask(kind='emotion', turn=turn)
        assert result['audio'] and result['video'] and math.isfinite(result['confidence']), result
        print('Original checkpoint ran with text, audio and an image.', flush=True)
        turn['frames'] = []
        result = ask(kind='emotion', turn=turn)
        assert result['audio'] and not result['video']
        print('Turning video off keeps only audio and text active.', flush=True)
    finally:
        worker.stdin.close()
        try:
            worker.wait(timeout=8)
        except subprocess.TimeoutExpired:
            worker.terminate()
            worker.wait(timeout=8)


if __name__ == '__main__':
    main()
