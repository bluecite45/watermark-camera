"""从金纳船务 Logo 生成 Android / iOS 启动图标。"""
import sys, os
from collections import deque
sys.path.insert(0, r'D:/Programs/py-libs')
from PIL import Image

SRC = r'C:\Users\11611\.workbuddy\clipboard-images\clipboard-2026-12-11T09-09-19-386Z-ebaee5c8.jpg'
PROJECT = r'C:\Users\11611\WorkBuddy\spaces\2026_12_08_08-22-46\watermark-camera'

im = Image.open(SRC).convert('RGB')
w, h = im.size
px = im.load()

# 清除右下角截图水印（中性浅灰的相机图标），仅处理右下角的浅灰像素，
# 不动任何红/蓝主体像素
for y in range(int(h * 0.72), h):
    for x in range(int(w * 0.88), w):
        r, g, b = px[x, y]
        if max(r, g, b) - min(r, g, b) < 22 and min(r, g, b) > 150:
            px[x, y] = (255, 255, 255)

# 收集高饱和度红/蓝像素（Logo 主体：红帆 + 蓝浪 + 蓝色文字）
candidates = set()
for y in range(h):
    for x in range(w):
        r, g, b = px[x, y]
        mx, mn = max(r, g, b), min(r, g, b)
        sat = mx - mn
        red_dominant = r > 120 and r - g > 45 and r - b > 35
        blue_dominant = b > 90 and b - r > 35 and b - g > 20
        if sat > 40 and (red_dominant or blue_dominant):
            candidates.add((x, y))

print('candidate pixels:', len(candidates))

# 连通域分析（4-邻接），剔除小面积孤立块（截图水印）
MIN_AREA = 400
seen = set()
big_points = []
for p in candidates:
    if p in seen:
        continue
    q = deque([p])
    seen.add(p)
    comp = []
    while q:
        cx, cy = q.popleft()
        comp.append((cx, cy))
        for nx, ny in ((cx-1,cy),(cx+1,cy),(cx,cy-1),(cx,cy+1)):
            np_ = (nx, ny)
            if np_ in candidates and np_ not in seen:
                seen.add(np_)
                q.append(np_)
    if len(comp) >= MIN_AREA:
        big_points.extend(comp)

print('big-component pixels:', len(big_points))
if not big_points:
    raise SystemExit('未检测到 Logo 主体')

minx = min(x for x, _ in big_points)
maxx = max(x for x, _ in big_points)
miny = min(y for _, y in big_points)
maxy = max(y for _, y in big_points)
print('source size:', (w, h))
print('logo bbox:', (minx, miny, maxx, maxy))

crop = im.crop((minx, miny, maxx + 1, maxy + 1))

S = 1024
canvas = Image.new('RGB', (S, S), 'white')
cw, ch = crop.size
scale = min((S * 0.86) / cw, (S * 0.86) / ch)
nw, nh = max(1, int(cw * scale)), max(1, int(ch * scale))
resized = crop.resize((nw, nh), Image.LANCZOS)
canvas.paste(resized, ((S - nw) // 2, (S - nh) // 2))

preview = os.path.join(PROJECT, 'tools', 'ic_launcher_preview.png')
canvas.save(preview)
print('preview:', preview)

android_sizes = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}
for density, size in android_sizes.items():
    d = os.path.join(PROJECT, 'android', 'app', 'src', 'main', 'res', 'mipmap-' + density)
    os.makedirs(d, exist_ok=True)
    canvas.resize((size, size), Image.LANCZOS).save(os.path.join(d, 'ic_launcher.png'))
    print('android', density, size)

ios_dir = os.path.join(PROJECT, 'ios', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset')
if os.path.isdir(ios_dir):
    for s in [20, 29, 40, 60, 76, 83.5, 1024]:
        sz = int(s)
        canvas.resize((sz, sz), Image.LANCZOS).save(os.path.join(ios_dir, 'Icon-%g.png' % s))
        print('ios', s)
print('DONE')
