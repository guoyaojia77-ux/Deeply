"""把你自己提供的像素图换成插件里的宠物。
用法：python tools/use_my_sprite.py 你的图.png [帧数]
- 图可以是单帧，也可以是横向排开的多帧条（每帧等宽，帧数写在第二个参数）。
- 按最近邻放大到 256×256 每帧，生成 assets/pet/ 下全部动画表；pack.json 不变。
- 你提供的图归你负责，插件只负责显示。"""
import os, sys
from PIL import Image

src = Image.open(sys.argv[1]).convert('RGBA')
n = int(sys.argv[2]) if len(sys.argv) > 2 else 1
fw = src.width // n
frames = []
for i in range(n):
    f = src.crop((i * fw, 0, (i + 1) * fw, src.height))
    scale = max(1, min(256 // f.width, 256 // f.height))
    f = f.resize((f.width * scale, f.height * scale), Image.NEAREST)
    canvas = Image.new('RGBA', (256, 256), (0, 0, 0, 0))
    canvas.paste(f, ((256 - f.width) // 2, 256 - f.height - 32), f)
    frames.append(canvas)
out = os.path.join(os.path.dirname(__file__), '..', 'assets', 'pet')
needs = {'idle': 4, 'thinking': 3, 'typing': 4, 'happy': 2, 'sleeping': 2, 'error': 2, 'notification': 2}
for name, count in needs.items():
    sheet = Image.new('RGBA', (256 * count, 256), (0, 0, 0, 0))
    for i in range(count):
        sheet.paste(frames[i % len(frames)], (256 * i, 0))
    sheet.save(os.path.join(out, name + '.png'))
print('已替换宠物图：', n, '帧')
