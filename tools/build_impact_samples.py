"""Build real tabletop and paddle impact assets from distinct recordings.

Requires 48 kHz / signed-16 mono WAV inputs (decode with ffmpeg first), numpy.
Use --paddle for Freesound 269718's single recorded paddle hit; four subtle
EQ/tail variants are derived from that take, not four independent recordings.
Use --youtube with four inspected --youtube-peaks for the requested video.
The tool deliberately requires a paddle source: tabletop bounces are not a
valid automatic substitute for a recorded paddle hit.
"""
import argparse
import hashlib
import json
import wave
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'assets/audio/impacts'
RATE = 48000
PADDLE_SOURCE = 'freesound_michorvath_269718'


def read_wav(path):
    with wave.open(str(path), 'rb') as f:
        if (f.getnchannels(), f.getsampwidth(), f.getframerate()) != (1, 2, RATE):
            raise ValueError('Expected 48 kHz, 16-bit, mono WAV: ' + str(path))
        return np.frombuffer(f.readframes(f.getnframes()), '<i2').astype(float) / 32768


def write_wav(path, samples, normalize_preview=False):
    if normalize_preview:
        samples = samples * min(1.0, 10**(-1 / 20) / max(float(np.max(np.abs(samples))), 1e-9))
    with wave.open(str(path), 'wb') as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes(np.round(np.clip(samples, -1, 1) * 32767).astype('<i2').tobytes())


def extract(source, peak_time, duration=.135):
    # Locate the actual attack in a 32 ms neighborhood before the energy peak.
    a = max(0, int((peak_time - .032) * RATE))
    b = min(len(source), int((peak_time + .004) * RATE))
    chunk = source[a:b]
    block = 48
    if len(chunk) < block:
        raise ValueError('Impact peak is outside the recording: ' + str(peak_time))
    env = np.sqrt(np.mean(chunk[:len(chunk)//block*block].reshape(-1, block)**2, axis=1))
    threshold = max(float(np.median(env[:8])) * 3.0, float(env.max()) * .18)
    above = np.flatnonzero(env >= threshold)
    onset = a + (int(above[0]) * block if len(above) else int(np.argmax(env)) * block)
    start = max(0, onset - int(.001 * RATE))
    end = min(len(source), start + int(duration * RATE))
    x = source[start:end].copy()
    x -= np.mean(x)
    # Gentle cleanup preserves the real recorded shell/blade resonances.
    padded = np.pad(x, (1024, 1024))
    freqs = np.fft.rfftfreq(len(padded), 1 / RATE)
    highpass = freqs**4 / (freqs**4 + 180.0**4)
    lowpass = 1 / np.sqrt(1 + (freqs / 16000.0)**8)
    x = np.fft.irfft(np.fft.rfft(padded) * highpass * lowpass, n=len(padded))[1024:-1024]
    t = np.arange(len(x)) / RATE
    x *= np.exp(-np.maximum(t - .025, 0) * 18)
    attack = min(len(x), int(.0004 * RATE))
    tail = min(len(x), int(.015 * RATE))
    x[:attack] *= np.linspace(0, 1, attack)
    x[-tail:] *= np.linspace(1, 0, tail)**2
    peak = float(np.max(np.abs(x)))
    if peak < 1e-5:
        raise ValueError('Selected impact contains no useful signal')
    x *= .78 / peak
    return x, start / RATE


def paddle_variant(clip, index):
    # Small broad EQ and decay changes, all from ONE actual paddle contact.
    body_db = [0.0, .6, -.6, .3][index]
    tail_damping = [0.0, 3.0, 6.0, 9.0][index]
    f = np.fft.rfftfreq(len(clip), 1 / RATE)
    shelf = 1 + (10**(body_db / 20) - 1) / (1 + (f / 1600)**4)
    x = np.fft.irfft(np.fft.rfft(clip) * shelf, n=len(clip))
    x *= np.exp(-np.maximum(np.arange(len(x)) / RATE - .012, 0) * tail_damping)
    # FFT EQ can wrap tiny tail values; keep both boundaries silent.
    x[:19] *= np.linspace(0, 1, 19)
    x[-720:] *= np.linspace(1, 0, 720)**2
    x *= .78 / float(np.max(np.abs(x)))
    return x, {'body_shelf_db': body_db, 'extra_tail_damping_per_second': tail_damping}


def preview_hit(clip, material, speed):
    # Offline approximation of SoundBank's material-specific response, no jitter.
    reference = 16 if material == 'paddle' else 9
    power = np.clip(np.log1p(speed / 1.8) / np.log1p(reference / 1.8), 0, 1)
    gain_db = -14 + 26 * np.sqrt(power) + (4 if material == 'paddle' else -2)
    if material == 'paddle':
        pitch, cutoff = .88 + .13 * power, 2400 + 6800 * power
    else:
        pitch, cutoff = .99 + .10 * power, 5600 + 10900 * power
    y = np.interp(np.arange(0, len(clip)-1, pitch), np.arange(len(clip)), clip)
    f = np.fft.rfftfreq(len(y), 1 / RATE)
    y = np.fft.irfft(np.fft.rfft(y) / np.sqrt(1 + (f / cutoff)**4), n=len(y))
    return y * 10**(gain_db / 20)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--local', type=Path, required=True)
    paddle_input = parser.add_mutually_exclusive_group(required=True)
    paddle_input.add_argument('--paddle', type=Path, help='Decoded Freesound 269718 paddle recording')
    paddle_input.add_argument('--youtube', type=Path)
    parser.add_argument('--paddle-peak', type=float, default=.089)
    parser.add_argument('--youtube-peaks', type=float, nargs=4)
    args = parser.parse_args()
    local = read_wav(args.local)
    sources = [('table', local, [1.150, 1.642, 2.044, 2.384], args.local, 'local_mp3')]
    if args.youtube:
        if not args.youtube_peaks:
            parser.error('--youtube-peaks requires four inspected paddle-contact times')
        sources.append(('paddle', read_wav(args.youtube), args.youtube_peaks, args.youtube, 'youtube_VPqat30N0FY'))
    else:
        sources.append(('paddle', read_wav(args.paddle), [args.paddle_peak] * 4, args.paddle, PADDLE_SOURCE))
    OUT.mkdir(parents=True, exist_ok=True)
    manifest = {'format': '48000 Hz, mono, signed 16-bit PCM', 'clips': []}
    preview, clips = [], {}
    for material, x, peaks, path, source_id in sources:
        source_hash = hashlib.sha256(path.read_bytes()).hexdigest()
        for number, peak in enumerate(peaks, 1):
            clip, start = extract(x, peak)
            processing = {}
            if source_id == PADDLE_SOURCE:
                clip, processing = paddle_variant(clip, number - 1)
            name = f'{material}_{number:02}.wav'
            write_wav(OUT / name, clip)
            entry = {'file': name, 'material': material, 'source': source_id,
                     'source_start_seconds': round(start, 6), 'duration_seconds': len(clip)/RATE,
                     'peak_dbfs': round(20*np.log10(np.max(np.abs(clip))), 3),
                     'source_wav_sha256': source_hash}
            if processing:
                entry.update({'recorded_take': 'paddle_contact_01', 'variant': number, 'processing': processing})
            manifest['clips'].append(entry)
            clips[(material, number)] = clip
            for speed in [1.0, 6.0, 16.0]:
                preview.extend([preview_hit(clip, material, speed), np.zeros(int(RATE*.27))])
    (OUT / 'manifest.json').write_text(json.dumps(manifest, indent=2)+'\n', encoding='utf-8')
    status_path = OUT / 'source_status.json'
    status = json.loads(status_path.read_text(encoding='utf-8')) if status_path.exists() else {}
    status.setdefault('local_mp3', {}).update({'status': 'integrated', 'used_for': ['table'], 'clip_count': 4})
    status[PADDLE_SOURCE] = {
        'status': 'integrated' if args.paddle else 'not_used', 'used_for': ['paddle'] if args.paddle else [],
        'title': 'Ping pong ball hit', 'author': 'michorvath',
        'source_page': 'https://freesound.org/people/michorvath/sounds/269718/',
        'source_description': 'A ping pong ball getting hit by a paddle.',
        'license': 'CC0-1.0', 'license_url': 'https://creativecommons.org/publicdomain/zero/1.0/',
        'download_url': 'https://cdn.freesound.org/previews/269/269718_3094998-hq.mp3',
        'download_format': 'HQ MP3 preview, 44100 Hz stereo; not the original WAV',
        'recorded_take_count': 1, 'clip_count': 4 if args.paddle else 0,
        'variants_note': 'Four subtle EQ/tail variants of one recorded paddle contact, not four independent takes',
    }
    video_status = status.setdefault('youtube_VPqat30N0FY', {})
    video_status.update({
        'url': 'https://www.youtube.com/watch?v=VPqat30N0FY',
        'status': 'integrated' if args.youtube else 'awaiting_source_file',
        'audio_available': bool(args.youtube), 'used_for': ['paddle'] if args.youtube else [],
        'clip_count': 4 if args.youtube else 0,
    })
    if args.youtube:
        video_status['input_wav_sha256'] = hashlib.sha256(args.youtube.read_bytes()).hexdigest()
    else:
        video_status.pop('input_wav_sha256', None)
    status['generated_material_sources'] = {material: source_id for material, _, _, _, source_id in sources}
    status_path.write_text(json.dumps(status, indent=2)+'\n', encoding='utf-8')
    preview_root = ROOT / '.tools/audio-source'
    preview_root.mkdir(parents=True, exist_ok=True)
    write_wav(preview_root / 'impact-preview.wav', np.concatenate(preview), normalize_preview=True)
    comparison = []
    for speed in [1.0, 6.0, 16.0]:
        for number in range(1, 5):
            for material in ['table', 'paddle']:
                comparison.extend([preview_hit(clips[(material, number)], material, speed), np.zeros(int(RATE*.32))])
    write_wav(preview_root / 'material-comparison.wav', np.concatenate(comparison), normalize_preview=True)
    print('Generated 4 tabletop recordings and 4 paddle variants with distinct source provenance.')
    print('Comparison: first tabletop, then paddle; four pairs each at 1, 6, 16 m/s.')


if __name__ == '__main__':
    main()
