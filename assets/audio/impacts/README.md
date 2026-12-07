# Material-Differentiated Impact Audio Samples

This directory contains 4 table bounce slices and 4 real paddle hit variants, all preloaded as 48 kHz mono 16-bit PCM clips (135 ms each). The four paddle variants are derived from a single real paddle-hit recording rather than four separate strikes. Preloading ensures zero disk reads, MP3 decoding, or oscillator synthesis during gameplay hits.

## Sources & Material Processing

- **Table Bounce Group (`table_01..04`)**: Extracted from user-provided `freesound_community-ping-pong-ball-100140.mp3` at approximately 1.150 s, 1.642 s, 2.044 s, and 2.384 s (original 24 kHz stereo, 5.784 s; upsampling to 48 kHz does not synthesize detail above 12 kHz). Used for hard table impacts, preserving high-frequency shell resonance.
- **Paddle Hit Group (`paddle_01..04`)**: Extracted from michorvath's [Ping pong ball hit (Freesound 269718)](https://freesound.org/people/michorvath/sounds/269718/), licensed under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) ("A ping pong ball getting hit by a paddle"). Sourced from the public 44.1 kHz stereo HQ MP3 preview (~0.454 s) starting around 0.086 s to retain a lower spectral centroid and crisp attack transient. The four variants differ only by broadband EQ adjustments within ±0.6 dB and subtle tail damping. Specific rubber or blade ply composition is not claimed beyond the source description.
- **Unfetched Video Reference**: `https://www.youtube.com/watch?v=VPqat30N0FY` remains unused due to automated login walls; the current paddle set is sourced strictly from the CC0 recording above.

`manifest.json` records material assignments, source provenance, source WAV SHA-256 hashes, trim offsets, durations, and variant processing parameters. `source_status.json` tracks active sources and pending references.

Common preprocessing applies transient alignment, sub-180 Hz rumble cleanup, >16 kHz roll-off, short-tail shaping, edge fades, and −2.16 dBFS peak normalization.

## Dynamic Playback

[scripts/sound_bank.gd](../../../scripts/sound_bank.gd) drives playback using pre-impact **relative normal approach speed**, suppressing contacts at or below 0.05 m/s:

| Material | Reference Max Speed | Pitch Range | Per-Voice Low-Pass | Bus Gain Range |
| --- | --- | --- | --- | --- |
| Paddle | 16 m/s | 0.88–1.01 | 2.4–9.2 kHz | −10 to +16 dB |
| Table | 9 m/s | 0.99–1.09 | 5.6–16.5 kHz | −16 to +10 dB |

Bus gains are applied per voice prior to 3D distance attenuation. Loudness follows `sqrt(power)` to improve mid-speed audibility, while pitch and cutoff follow linear `power`; paddle voices receive an extra +4 dB boost to compensate for the short transient energy.

- Additional per-hit randomization: pitch ±2.2%, cutoff ±6%, loudness ±0.6 dB. Even at opposing random extremes at equal speed, table bounces remain higher-pitched and brighter than paddle hits.
- Each group rotates randomly across its 4 clips while avoiding consecutive repeats.
- Paddle events play only paddle clips; table and rim events play table clips; floor and net impacts reuse table clips with reduced pitch, cutoff, and gain.
- Spatial playback supports 3D positioning and 12-voice polyphony with 0 dB base player gain, no boost inside 1 m, inverse-distance attenuation beyond 1 m, and a 32 m cutoff. All 13 custom audio buses (12 per-voice filter buses routed through a −1 dBFS peak-limited impact bus to Master) are cleaned up on exit.
- Score, match-end, and UI feedback retain synthesized tones.

## Paddle-Hand Haptics

`HumanPlayer.haptic_paddle_hit()` pulses only the active paddle-hand controller. Relative normal speeds from 0.05 to 18 m/s map to 0.06–0.28 intensity and 12–26 ms duration (capped above 18 m/s), delegating frequency (`0`) to the OpenXR device. Haptics are suppressed for AI hits, non-live phases, or missing/inactive controllers; hand-switch and serve-toss feedback remain intact.

## Regeneration & Auditioning

Decode the two distinct source recordings and rebuild the impact clips:

```powershell
ffmpeg -i '.tools/audio-source/freesound_community-ping-pong-ball-100140.mp3' -ar 48000 -ac 1 -c:a pcm_s16le .tools/audio-source/local.wav
ffmpeg -i .tools/audio-source/paddle-candidate.mp3 -ar 48000 -ac 1 -c:a pcm_s16le .tools/audio-source/paddle-recorded.wav
python tools/build_impact_samples.py --local .tools/audio-source/local.wav --paddle .tools/audio-source/paddle-recorded.wav
```

Preview files generated in `.tools/audio-source/`:

- `material-comparison.wav`: Alternating table and paddle pairs at light, medium, and heavy speeds (1 / 6 / 16 m/s).
- `impact-preview.wav`: Individual clips played across light, medium, and heavy velocities.
- `spatial-distance-preview.wav`: Captured from a real `AudioServer` pass (4 m/s paddle hits at 0.75 m, 4 m, and 6 m; 2 m table bounce; two stacked 16 m/s hits at 0.5 m).

## Verification

Audio tests verify spectral separation of imported PCM assets, material distinction across equal-speed and random-extreme trials, per-voice bus routing and filter isolation, and clean bus teardown on exit. Haptic tests verify native OpenXR dispatch using real `XRController3D` nodes and a test `XRInterfaceExtension`.

```powershell
./tests/run_tests.ps1 -Godot 'godot' -RenderFps 90
& 'godot' --xr-mode off --audio-driver Dummy --rendering-method mobile --rendering-driver d3d12 --resolution 320x240 --path . --scene res://tests/audio_test.tscn -- --no-debug-log
```

Append `--write-audio-preview` to the Dummy mixer command to export `spatial-distance-preview.wav`. See [Testing & Diagnostics](../../../tests/README.md) for current regression status; historical logs must not be treated as current hardware acceptance.
