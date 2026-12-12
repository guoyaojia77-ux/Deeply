"""给「连点彩虹猫放流星雨」裁一张横排序列帧：assets/fx/flying.png。

用法（在 plugins/rainbow-cat 目录下）：
    python tools/make_fx.py          # 默认取 happy 的前 2 帧
    python tools/make_fx.py 1        # 只要第 1 帧

规则：
- 帧尺寸从 assets/pet/pack.json 读（frameW / frameH / cols / frames），不写死。
- 直接从 assets/pet/happy.png（没有就用 idle.png）左侧裁前 N 帧，**原样复制像素**，
  不缩放、不重画、不调色；输出还是同样的帧高。
- 输出 assets/fx/flying.png，宽度 = frameW × N。改完在 main.js 里把 frames 改成 N。
"""
import json
import os
import sys

from PIL import Image

DEFAULT_FRAMES = 2


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.normpath(os.path.join(here, '..'))
    pack_path = os.path.join(root, 'assets', 'pet', 'pack.json')
    if not os.path.isfile(pack_path):
        raise SystemExit('找不到 %s' % pack_path)
    with open(pack_path, encoding='utf-8') as f:
        pack = json.load(f)

    anims = pack.get('animations') or {}
    name = 'happy' if 'happy' in anims else 'idle'
    if name not in anims:
        raise SystemExit('pack.json 里既没有 happy 也没有 idle')
    anim = anims[name]

    fw = int(anim['frameW'])
    fh = int(anim['frameH'])
    sheet = anim['sheet']
    listed = len(anim.get('frames') or [])
    cols = int(anim.get('cols') or 0)
    total = listed or cols
    if total <= 0:
        raise SystemExit('%s 没有可用的帧' % name)

    want = DEFAULT_FRAMES
    if len(sys.argv) > 1:
        try:
            want = int(sys.argv[1])
        except ValueError:
            raise SystemExit('帧数要是整数：%s' % sys.argv[1])
    n = max(1, min(want, total))

    src_path = os.path.join(root, 'assets', 'pet', sheet)
    if not os.path.isfile(src_path):
        raise SystemExit('找不到帧条 %s' % src_path)
    im = Image.open(src_path).convert('RGBA')
    expect_w = fw * (cols or total)
    if im.size not in ((expect_w, fh), (fw * total, fh)):
        raise SystemExit('%s 尺寸 %dx%d，和 pack.json 的 frameW=%d frameH=%d cols=%d 对不上'
                         % (sheet, im.width, im.height, fw, fh, cols))

    strip = im.crop((0, 0, fw * n, fh))  # 原样裁切，像素不动
    out_dir = os.path.join(root, 'assets', 'fx')
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, 'flying.png')
    strip.save(out_path)
    print('%s -> %s' % (sheet, os.path.relpath(out_path, root)))
    print('%d 帧，每帧 %dx%d，总尺寸 %dx%d（main.js 里写 frames: %d）'
          % (n, fw, fh, strip.width, strip.height, n))


if __name__ == '__main__':
    main()
