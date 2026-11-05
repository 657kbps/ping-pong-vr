#!/usr/bin/env python3
"""Make a standalone coordinate replay from PICO and AI regression samples."""
import argparse
import importlib.util
import json
import math
from pathlib import Path

HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("motion", HERE / "analyze_pico_motion.py")
M = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(M)


def main():
    parser = argparse.ArgumentParser(__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("analysis", type=Path)
    parser.add_argument("live_traces", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    analysis = json.loads(args.analysis.read_text())
    live = json.loads(args.live_traces.read_text())
    selections = {}
    for side in ("front", "back"):
        human = [s for s in analysis["roles"]["human"]["contacts"]
                 if s["rubber"] and s["blade"][2] * (1 if side == "front" else -1) > .12
                 and s["shaft"][2] * (1 if side == "front" else -1) > .6
                 and .85 < s["blade"][1] < 1.3]
        score = lambda s: abs(s["speed_m_s"] - 2.8) + .3 * abs(s["angular_speed_rad_s"] - 4.5) + .015 * abs(math.degrees(math.acos(max(-1., min(1., s["shaft"][1])))) - 90)
        selections[f"human_{side}"] = min(human, key=score)
        old = [s for s in analysis["roles"]["ai"]["contacts"] if s["rubber"]]
        selections[f"old_{side}"] = min(old, key=lambda s: abs(s["speed_m_s"] - 2.8) +
                                       .2 * s["angular_speed_rad_s"] + abs(s["blade"][2] - selections[f"human_{side}"]["blade"][2]))
    frames = {key: {} for key in selections}
    with args.capture.open() as source:
        for line in source:
            record = json.loads(line)
            if record.get("event") != "collision_tick":
                continue
            tick = record["data"]
            number = tick["physics_frame"]
            wanted = [key for key, contact in selections.items() if abs(number - contact["frame"]) <= 63]
            if not wanted:
                continue
            roles = {p["id"]: p["controlled_by"] for p in tick.get("tracking", [])}
            for paddle in tick.get("paddle_motions", []):
                role = roles.get(paddle["id"])
                if role not in ("human", "ai"):
                    continue
                q = paddle["rotation"]
                shaft = M._MATH.rotate(q, (0, 1, 0))
                normal = M._MATH.rotate(q, (0, 0, 1))
                blade = M._MATH.add(paddle["origin"], M._MATH.scale(shaft, .165))
                sample = {"blade": M.facing_player(blade, role), "grip": M.facing_player(paddle["origin"], role),
                          "shaft": M.facing_player(shaft, role), "normal": M.facing_player(normal, role),
                          "speed": math.dist(M._MATH.point_velocity(paddle, blade, 0), (0, 0, 0)),
                          "omega": math.dist(paddle["angular_velocity"], (0, 0, 0)), "phase": "实测"}
                for key in wanted:
                    if key.startswith("human_") != (role == "human"):
                        continue
                    frames[key][number] = dict(sample, t=(number - selections[key]["frame"]) / 180)
    datasets = {key: {"samples": [value[k] for k in sorted(value)], "hit": selections[key]}
                for key, value in frames.items()}
    for side in ("front", "back"):
        hits = [hit for hit in live["hits"] if hit["level"] == 6 and hit["rubber"] == side and
                any(f["label"] == hit["label"] for f in live["frames"])]
        hit = min(hits, key=lambda h: 0 if h["label"].startswith("wide_") else 1)
        samples = []
        for f in live["frames"]:
            t = f["time"] - hit["time"]
            if f["label"] != hit["label"] or abs(t) > .35:
                continue
            samples.append({"t": t, "blade": M.facing_player(f["position"], "ai"), "grip": M.facing_player(f["grip"], "ai"),
                            "shaft": M.facing_player(f["shaft"], "ai"), "normal": M.facing_player(f["normal"], "ai"),
                            "speed": math.dist(f["velocity"], (0, 0, 0)), "omega": math.dist(f["angular"], (0, 0, 0)),
                            "phase": {"READY": "准备", "TRACK": "引拍", "STRIKE": "挥拍", "RECOVER": "随挥"}[f["phase"]]})
        datasets[f"new_{side}"] = {"samples": samples, "hit": hit}
    html = HTML.replace("__DATA__", json.dumps(datasets, ensure_ascii=False, separators=(",", ":")))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(html)
    print(json.dumps({"output": str(args.output), "selections": selections,
                      "samples": {key: len(value["samples"]) for key, value in datasets.items()}}, ensure_ascii=False))


HTML = r'''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>球拍动作坐标对比</title><style>
*{box-sizing:border-box}body{margin:0;background:#0d1421;color:#e6eef9;font:15px/1.65 system-ui,"Noto Sans CJK SC",sans-serif}main{max-width:1220px;margin:40px auto;padding:0 25px}h1{font-size:30px;margin:0 0 10px}p{color:#abbdd3;max-width:1000px}.tag{color:#81ded5;font-size:12px;letter-spacing:2px}.controls{display:flex;gap:14px;flex-wrap:wrap;align-items:center;background:#182336;border-radius:12px;padding:15px;margin:25px 0 18px}button,select{background:#253a55;border:1px solid #416081;border-radius:7px;color:#eff6ff;padding:9px 15px;font:inherit}input{accent-color:#7bd9d2;flex:1;min-width:180px}.titles,.stats{display:grid;grid-template-columns:repeat(3,1fr);gap:14px}.titles div,.stats div{background:#172337;border-radius:10px;padding:13px 18px}.titles b{display:block;font-size:18px}.titles small,.stats small{color:#9eb1cb}.titles div:nth-child(1){border-top:3px solid #67d7cc}.titles div:nth-child(2){border-top:3px solid #f8bd68}.titles div:nth-child(3){border-top:3px solid #b5a3ff}canvas{display:block;width:100%;background:#111c2e;border-radius:12px;margin:12px 0}.note{border-left:3px solid #416b8e;padding-left:15px;font-size:13px}footer{margin-top:25px;font-size:13px;color:#8ca1bb}@media(max-width:650px){main{padding:0 12px}.titles small{display:none}.titles b{font-size:14px}.stats{font-size:12px}.titles div,.stats div{padding:8px}h1{font-size:24px}}
</style><main><div class="tag">PADDLE MOTION · 180 Hz PHYSICS</div><h1>握柄、拍面与挥拍的连续变化</h1><p>左侧来自你的 PICO 实测，中间为旧 AI 实测，右侧为新 AI 的真实碰撞回归。三者统一到玩家朝向：AI 绕 Y 轴旋转 180°，没有镜像反射；位置保留球台坐标，时间以各自触球为零点。</p>
<div class="controls"><label>接触侧 <select id="side"><option value="front">正手侧 / AI 正手</option><option value="back" selected>反手侧 / AI 反手</option></select></label><button id="play">暂停</button><select id="speed" aria-label="播放速度"><option value="0.25" selected>0.25× 慢放</option><option value="0.5">0.5×</option><option value="1">1×</option></select><input id="time" aria-label="相对触球时间" type="range" min="-350" max="350" value="0"><output id="clock">0 ms</output></div>
<div class="titles"><div><b>你的球拍</b><small>实测选例 · 柄轴接近水平</small></div><div><b>旧 AI</b><small>实测选例 · 两侧都使用正面</small></div><div><b>新 AI</b><small>实球回归 · 加减速、换面、转腕</small></div></div>
<canvas id="view" width="1160" height="430" aria-label="三组球拍三维坐标与动作轨迹"></canvas><div class="stats" id="stats"></div>
<p class="note">彩色轨迹为拍面中心，棕色线段为握柄，红色与黑色为两面胶皮。淡色十字标记各例触球时的拍面中心。实机仅在近拍时记录，缺失段显示“这段未记录”，不会补成停拍。新 AI 的阶段来自实际状态机。</p>
<footer>这些是不同来球的动作示例，不是同一来球下的配对实验；玩家按球台横向位置选例，未推断手臂动作。实机姿态、XR 速度采样及新 AI 的物理跟随存在离散误差；回球落点与速度保持情况以完整回归日志为准。页面自包含，可离线播放。</footer></main>
<script>
const data=__DATA__, canvas=document.querySelector('#view'),ctx=canvas.getContext('2d');
const slider=document.querySelector('#time'),side=document.querySelector('#side'),clock=document.querySelector('#clock'),play=document.querySelector('#play');
let active=true,t=-.25,last=performance.now();const colors=['#67d7cc','#f8bd68','#b5a3ff'];
function project(p,col){return [col*1160/3+1160/6+p[2]*210+(p[0]+1.35)*78,278-(p[1]-.90)*228+(p[0]+1.35)*45]}
function line(a,b,color,width=1){ctx.strokeStyle=color;ctx.lineWidth=width;ctx.beginPath();ctx.moveTo(...a);ctx.lineTo(...b);ctx.stroke()}
function dot(p,color,r){ctx.fillStyle=color;ctx.beginPath();ctx.arc(...p,r,0,Math.PI*2);ctx.fill()}
function sample(samples,time){let best=null,dist=Infinity;for(const s of samples){const d=Math.abs(s.t-time);if(d<dist){dist=d;best=s}}return dist<.012?best:null}
function cross(a,b){return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]}
function draw(){const sets=['human','old','new'].map(k=>data[k+'_'+side.value]);ctx.clearRect(0,0,1160,430);let stats=[];
sets.forEach((set,col)=>{ctx.save();ctx.beginPath();ctx.rect(col*1160/3,0,1160/3,430);ctx.clip();
for(let x=-1.37;x<=.01;x+=.274)line(project([x,.76,-.7625],col),project([x,.76,.7625],col),'#29415b');
for(let z=-.7625;z<=.7626;z+=.2542)line(project([-1.37,.76,z],col),project([0,.76,z],col),'#29415b');
line(project([-1.37,.76,-.7625],col),project([-1.37,.76,.7625],col),'#7895ae',2);
const samples=set.samples;for(let i=1;i<samples.length;i++){if(samples[i].t-samples[i-1].t>.025)continue;line(project(samples[i-1].blade,col),project(samples[i].blade,col),colors[col]+'66',1.4)}
const zero=sample(samples,0);if(zero){const p=project(zero.blade,col);line([p[0]-5,p[1]],[p[0]+5,p[1]],'#9fb1c8');line([p[0],p[1]-5],[p[0],p[1]+5],'#9fb1c8')}
const s=sample(samples,t);ctx.fillStyle='#b8cbe1';ctx.font='14px system-ui';ctx.fillText('Y 高度 · m',col*1160/3+15,30);ctx.fillText('Z 横向  →',col*1160/3+245,405);
if(s){const axis=cross(s.shaft,s.normal);line(project(s.grip,col),project(s.blade,col),'#d8a16d',7);ctx.beginPath();for(let k=0;k<=48;k++){const a=k/48*2*Math.PI,p=s.blade.map((v,j)=>v+.079*(Math.cos(a)*axis[j]+Math.sin(a)*s.shaft[j]));const xy=project(p,col);if(k===0)ctx.moveTo(...xy);else ctx.lineTo(...xy)}ctx.closePath();ctx.fillStyle=s.normal[0]>.01?'#e55e64':'#2a3341';ctx.fill();ctx.strokeStyle='#dce8f5';ctx.lineWidth=1.5;ctx.stroke();dot(project(s.grip,col),'#e8c39b',4);dot(project(s.blade,col),colors[col],2.5);
ctx.fillText(s.phase,col*1160/3+18,58);const angle=Math.acos(Math.max(-1,Math.min(1,s.shaft[1])))*180/Math.PI;
stats.push(`<div><b>${s.speed.toFixed(2)} m/s · ${s.omega.toFixed(2)} rad/s</b><br><small>拍心高 ${s.blade[1].toFixed(3)} m · 柄轴与竖直 ${angle.toFixed(0)}°</small></div>`)
}else{ctx.fillStyle='#d6b480';ctx.fillText('这段未记录',col*1160/3+130,200);stats.push('<div>这段未记录<br><small>保持数据缺口</small></div>')}
ctx.restore();if(col<2)line([(col+1)*1160/3,0],[(col+1)*1160/3,430],'#334258')});document.querySelector('#stats').innerHTML=stats.join('');clock.value=`${Math.round(t*1000)} ms`;slider.value=Math.round(t*1000)}
function frame(now){if(active){t+=(now-last)/1000*Number(document.querySelector('#speed').value);if(t>.35)t=-.35}last=now;draw();requestAnimationFrame(frame)}
play.onclick=()=>{active=!active;play.textContent=active?'暂停':'播放'};slider.oninput=()=>{t=Number(slider.value)/1000;active=false;play.textContent='播放';draw()};side.onchange=draw;requestAnimationFrame(frame);
</script></html>'''

if __name__ == "__main__":
    main()
