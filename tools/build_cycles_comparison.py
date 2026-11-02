from pathlib import Path
import json, base64
import numpy as np
from PIL import Image, ImageDraw, ImageFont
root=Path(__file__).resolve().parents[1]
out=root/'tests/results/cycles-match'
views=['Camera_Interior','Camera_Door_Overview','Camera_Door_Detail']
labels=['Interior','Door overview','Door detail']
font=ImageFont.truetype('C:/Windows/Fonts/segoeui.ttf',24)
small=ImageFont.truetype('C:/Windows/Fonts/segoeui.ttf',19)
sheet=Image.new('RGB',(1800,1320),'#172126');d=ImageDraw.Draw(sheet)
for j,title in enumerate(['Blender / Cycles reference','Godot / previous','Godot / new baked lighting']):d.text((j*600+16,10),title,font=font,fill='white')
metrics=[];imgs={}
for i,(v,label) in enumerate(zip(views,labels)):
    row={}
    for j,prefix in enumerate(['blender','before','accepted']):
        p=out/f'{prefix}_{v}.png';im=Image.open(p).convert('RGB')
        row[prefix]=np.asarray(im,dtype=float)
        sheet.paste(im.resize((600,400),Image.Resampling.LANCZOS),(j*600,70+i*420))
        imgs[f'{prefix}_{v}']='data:image/png;base64,'+base64.b64encode(p.read_bytes()).decode()
    old=float(np.abs(row['before']-row['blender']).mean());new=float(np.abs(row['accepted']-row['blender']).mean())
    metrics.append({'view':v,'previous_mean_absolute_rgb_error':round(old,3),'current_mean_absolute_rgb_error':round(new,3),'error_reduction_percent':round((old-new)/old*100,1)})
    d.text((12,48+i*420),label,font=small,fill='#adcbd8')
sheet.save(out/'comparison.png')
(out/'metrics.json').write_text(json.dumps(metrics,indent=2),encoding='utf-8')
html='''<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>Blender / Godot 光照验收</title><style>body{margin:30px auto;max-width:1200px;background:#101a20;color:#e3ecef;font:16px system-ui}button{padding:10px;margin:6px;background:#294553;color:white;border:1px solid #60899a;border-radius:6px;cursor:pointer}.stage{position:relative;aspect-ratio:1.5;background:#000;overflow:hidden}.stage img{position:absolute;width:100%;height:100%}#left{clip-path:inset(0 50% 0 0)}input{width:100%}table{border-collapse:collapse;width:100%}td,th{padding:12px;text-align:left;border-bottom:1px solid #39515c}.note{color:#b3c8d0;line-height:1.7}</style><h1>Blender / Godot 光照验收</h1><p>三个相同机位，1200 × 800。拖动滑块：左侧 Blender 参考，右侧 Godot。</p><nav id="tabs"></nav><button onclick="old=!old;show()">切换 Godot 修改前 / 修改后</button><span id="mode"></span><div class="stage"><img id="right"><img id="left"></div><input type="range" min="0" max="100" value="50" oninput="document.querySelector('#left').style.clipPath=`inset(0 ${100-this.value}% 0 0)`"><p class="note">Cycles 48 samples，房间 4096² / 球台 2048²，UV2 图集；Blender AgX Medium High Contrast，曝光 +0.1。Godot 使用线性色调映射显示已调色图集。磨砂玻璃与桌面随视角变化的宽反射使用移动端近似。门打开后，墙地面上的静态阴影不会实时重烘。桌面 Vulkan Mobile 已验证；未进行头显实机验收。</p><h2>整帧平均 RGB 绝对误差（0–255，越低越接近）</h2><p class="note">这个数值用于同机位辅助比较，不能单独证明视觉或交互验收通过。</p><table><thead><tr><th>机位</th><th>修改前</th><th>修改后</th><th>误差减少</th></tr></thead><tbody id="metrics"></tbody></table><script>'''
html+='const images='+json.dumps(imgs)+';const views='+json.dumps(views)+';const names=["室内正视","门侧全景","双门细节"];const metrics='+json.dumps(metrics)+';'
html+='''let index=0,old=false;const tabs=document.querySelector('#tabs');names.forEach((n,i)=>{const b=document.createElement('button');b.textContent=n;b.onclick=()=>{index=i;show()};tabs.appendChild(b)});function show(){document.querySelector('#left').src=images['blender_'+views[index]];document.querySelector('#right').src=images[(old?'before':'accepted')+'_'+views[index]];document.querySelector('#mode').textContent=old?'显示修改前':'显示修改后'};document.querySelector('#metrics').innerHTML=metrics.map((m,i)=>`<tr><td>${names[i]}</td><td>${m.previous_mean_absolute_rgb_error}</td><td>${m.current_mean_absolute_rgb_error}</td><td>${m.error_reduction_percent}%</td></tr>`).join('');show()</script></html>'''
(out/'comparison.html').write_text(html,encoding='utf-8')
print(json.dumps(metrics,indent=2))
