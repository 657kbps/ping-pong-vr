"""Check repeat-phase attribution and retain post-warmup zero-FPS stalls."""
import json
import runpy
import sys
from pathlib import Path

out = Path(__file__).resolve().parents[1] / 'tests/results/performance-summary-regression'
out.mkdir(parents=True, exist_ok=True)
lines = []
def log(t, tag, message):
    lines.append(f'11-02 19:00:{t:06.3f} 123 456 I {tag}: {message}')
def phase(t, name):
    log(t, 'godot', 'PERF_PHASE ' + name)
    log(t, 'godot', 'PERF ' + json.dumps({'phase':name, 'elapsed':0.0}))
def metric(t, fps):
    log(t, 'PxrMetric', f'FPS={fps}/90,AppSW=off,FrmCpu=1.00ms,FrmGpu=8.00ms,FrmTime=11.11ms,GPU=80%/490Mhz,GPUTemp=70.0C,Pkg=com.miragevr.tt')
log(0, 'godot', 'PERF_CONFIG {}')
phase(0, 'rally')
metric(1, 70)  # warmup
metric(4, 90)
metric(5, 0)  # real stall must not disappear
phase(10, 'net')
metric(14, 90)
phase(20, 'rally')
metric(21, 60)  # warmup of second visit
metric(24, 89)
path = out / 'device.log'
path.write_text('\n'.join(lines), encoding='utf-8')
result = out / 'summary.json'
sys.argv = ['summarize_pico_performance.py', str(path), '--out', str(result)]
runpy.run_path('tools/summarize_pico_performance.py', run_name='__main__')
s = json.loads(result.read_text())[0]['summary']
assert s['rally']['n'] == 3 and s['rally']['fps']['min'] == 0, s
assert s['rally']['fps']['mean'] == round(179/3, 3), s
assert s['net']['n'] == 1, s
print('PERFORMANCE SUMMARY REGRESSION: passed')
