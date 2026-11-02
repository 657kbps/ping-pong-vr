"""Summarize PICO PxrMetric samples joined with opt-in Godot scenario markers."""
import argparse
import json
import re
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

    for line in text.splitlines():
        match = re.match(r'\d\d-\d\d (\d\d:\d\d:\d\d\.\d+)\s+(\d+)\s+\d+\s+\w\s+\S+\s*:\s*(.*)', line)
        if not match:
            continue
        time, pid, message = match.groups()
        if message.startswith('PERF_CONFIG '):
            by_pid[pid] = {'file': str(path), 'pid': pid, 'samples': [], 'engine_samples': []}
            phases[pid] = ('startup', 0.0)
        if message.startswith('PERF_PHASE '):
            phase_name = message.split(None, 1)[1].strip()
            phase_starts[pid] = (phase_name, seconds(time))
        if message.startswith('PERF '):
            sample = json.loads(message[5:])
            sample['time'] = time
            by_pid.setdefault(pid, {'file': str(path), 'pid': pid, 'samples': [], 'engine_samples': []})['engine_samples'].append(sample)
            phases[pid] = (sample['phase'], sample['elapsed'])
        metric = re.search(r'FPS=(\d+)/(\d+).*?AppSW=(\w+).*?FrmCpu=([\d.]+)ms,FrmGpu=([\d.]+)ms,FrmTime=([\d.]+)ms.*?GPU=(\d+)%/(\d+)Mhz,GPUTemp=([\d.]+)C.*?Pkg=([^,\s]+)', message)
        if metric and metric[10] == 'com.miragevr.tt':
            phase, elapsed = phases.get(pid, ('unmarked', 0.0))
            fps, target, app_sw, cpu, gpu, frame, usage, clock, temp = metric.groups()[:9]
            sample = dict(time=time, phase=phase, elapsed=elapsed,
                          phase_age_s=seconds(time) - phase_starts.get(pid, ('startup', seconds(time)))[1],
                          fps=int(fps), target=int(target), app_sw=app_sw,
                          cpu_ms=float(cpu), gpu_ms=float(gpu), frame_ms=float(frame), gpu_usage=int(usage), gpu_mhz=int(clock), gpu_temp_c=float(temp))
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
                                      'p95': round(values[min(len(values)-1, int(len(values)*0.95))], 3), 'max': round(values[-1], 3)}
            summary[phase]['app_sw'] = sorted({s['app_sw'] for s in samples})
        run['summary'] = summary
        results.append(run)
        print(path.name, 'pid=' + run['pid'])
        for phase, s in summary.items():
            print(f"  {phase:10s} n={s['n']:3d} FPS={s['fps']['min']:.0f}..{s['fps']['max']:.0f} mean={s['fps']['mean']:.1f} GPU={s['gpu_ms']['mean']:.2f}ms p95={s['gpu_ms']['p95']:.2f} clock={s['gpu_mhz']['mean']:.0f}MHz temp_max={s['gpu_temp_c']['max']:.1f}C AppSW={s['app_sw']}")
if args.out:
    Path(args.out).write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding='utf-8')
