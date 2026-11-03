"""Summarize PICO PxrMetric samples joined with opt-in Godot scenario markers."""
import argparse
import json
import re
from datetime import datetime
from pathlib import Path
from statistics import mean


def seconds(timestamp):
    hours, minutes, seconds = timestamp.split(':')
    return int(hours) * 3600 + int(minutes) * 60 + float(seconds)


parser = argparse.ArgumentParser()
parser.add_argument('logs', nargs='+')
parser.add_argument('--out')
args = parser.parse_args()
results = []
for filename in args.logs:
    path = Path(filename)
    text = path.read_text(encoding='utf-8-sig', errors='replace')
    by_pid = {}
    phases = {}
    phase_starts = {}
    backends = {}
    effective = {}

    for line in text.splitlines():
        match = re.match(r'(\d\d-\d\d) (\d\d:\d\d:\d\d\.\d+)\s+(\d+)\s+\d+\s+\w\s+\S+\s*:\s*(.*)', line)
        if not match:
            continue
        day, time, pid, message = match.groups()
        # Include the day so warmup remains valid across midnight.
        stamp = datetime.strptime('2000-' + day, '%Y-%m-%d').toordinal() * 86400 + seconds(time)
        if message.startswith('PHYSICS_BACKEND '):
            backends[pid] = json.loads(message[len('PHYSICS_BACKEND '):])
        if message.startswith('PERF_EFFECTIVE '):
            effective[pid] = json.loads(message[len('PERF_EFFECTIVE '):])
        if message.startswith('PERF_CONFIG '):
            by_pid[pid] = {'file': str(path), 'pid': pid, 'samples': [], 'engine_samples': []}
            phases[pid] = ('startup', 0.0)
        if message.startswith('PERF_PHASE '):
            phase_name = message.split(None, 1)[1].strip()
            phase_starts[pid] = (phase_name, stamp)
        if message.startswith('PERF '):
            sample = json.loads(message[5:])
            sample['time'] = time
            by_pid.setdefault(pid, {'file': str(path), 'pid': pid, 'samples': [], 'engine_samples': []})['engine_samples'].append(sample)
            phases[pid] = (sample['phase'], sample['elapsed'])
        metric = re.search(r'FPS=(\d+)/(\d+).*?AppSW=(\w+).*?FrmCpu=([\d.]+)ms,FrmGpu=([\d.]+)ms,FrmTime=([\d.]+)ms.*?GPU=(\d+)%/(\d+)Mhz,GPUTemp=([\d.]+)C.*?Pkg=([^,\s]+)', message)
        if metric and metric[10] == 'com.miragevr.tt':
            # Ordinary play has no opt-in PERF markers. Anchor its warmup once,
            # rather than assigning age zero to every sample and dropping all.
            phase_starts.setdefault(pid, ('unmarked', stamp))
            phase, elapsed = phases.get(pid, ('unmarked', 0.0))
            fps, target, app_sw, cpu, gpu, frame, usage, clock, temp = metric.groups()[:9]
            sample = dict(time=time, phase=phase, elapsed=elapsed,
                          phase_age_s=stamp - phase_starts[pid][1],
                          fps=int(fps), target=int(target), app_sw=app_sw,
                          cpu_ms=float(cpu), gpu_ms=float(gpu), frame_ms=float(frame), gpu_usage=int(usage), gpu_mhz=int(clock), gpu_temp_c=float(temp))
            for label, key, integer in [('MTP', 'mtp_ms', False), ('FrmEarly', 'frame_early', True), ('FrmLate', 'frame_late', True)]:
                value = re.search(rf'{label}=([\d.]+)', message)
                if value:
                    sample[key] = int(value[1]) if integer else float(value[1])
            by_pid.setdefault(pid, {'file': str(path), 'pid': pid, 'samples': [], 'engine_samples': []})['samples'].append(sample)
    run_metadata = path.parent / 'run.json'
    current_pid = None
    if run_metadata.exists():
        current_pid = str(json.loads(run_metadata.read_text(encoding='utf-8-sig'))['app_pid']).strip()
    for run in by_pid.values():
        if current_pid and run['pid'] != current_pid:
            continue
        summary = {}
        for phase in sorted({s['phase'] for s in run['samples']}):
            samples = [s for s in run['samples'] if s['phase'] == phase and s['phase_age_s'] >= 3.0]
            if not samples:
                continue
            summary[phase] = {'n': len(samples)}
            for key in ('fps', 'gpu_ms', 'cpu_ms', 'frame_ms', 'gpu_mhz', 'gpu_temp_c'):
                values = sorted(s[key] for s in samples)
                summary[phase][key] = {'min': round(values[0], 3), 'mean': round(mean(values), 3),
                                      'p95': round(values[min(len(values)-1, int(len(values)*0.95))], 3),
                                      'p99': round(values[min(len(values)-1, int(len(values)*0.99))], 3), 'max': round(values[-1], 3)}
            summary[phase]['app_sw'] = sorted({s['app_sw'] for s in samples})
            summary[phase]['target_rates'] = sorted({s['target'] for s in samples})
            summary[phase]['samples_below_target_minus_one'] = sum(s['fps'] < s['target'] - 1 for s in samples)
            summary[phase]['samples_over_frame_budget'] = sum(s['target'] > 0 and s['frame_ms'] > 1000 / s['target'] for s in samples)
            summary[phase]['runtime_late_samples'] = sum(s.get('frame_late', 0) > 0 for s in samples)
        run['physics_backend'] = backends.get(run['pid'])
        run['effective_config'] = effective.get(run['pid'])
        run['summary'] = summary
        results.append(run)
        print(path.name, 'pid=' + run['pid'])
        for phase, s in summary.items():
            print(f"  {phase:10s} n={s['n']:3d} FPS={s['fps']['min']:.0f}..{s['fps']['max']:.0f} mean={s['fps']['mean']:.1f} GPU={s['gpu_ms']['mean']:.2f}ms p95={s['gpu_ms']['p95']:.2f} clock={s['gpu_mhz']['mean']:.0f}MHz temp_max={s['gpu_temp_c']['max']:.1f}C AppSW={s['app_sw']}")
if args.out:
    Path(args.out).write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding='utf-8')
