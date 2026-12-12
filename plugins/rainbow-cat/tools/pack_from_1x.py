"""把像素工坊里改好的 1× 帧条铺回插件的 256×256 帧条。

用法（在 plugins/rainbow-cat 目录下）：
    python tools/pack_from_1x.py                 # 默认读像素工坊的 scratch/rainbow-cat
    python tools/pack_from_1x.py 你的目录          # 指定源目录

规则：
- 源目录放 7 张 1× 帧条，文件名与 pack.json 一致，按「帧数」横向等宽切分。
- 同目录的 _layout.json 是版式（起稿格 54×32、放大 4×、贴入偏移），有它就原位放大。
- 写之前会先把 assets/pet/ 里同名旧图备份到 tools/_pet_backups/<时间戳>/，
  所以「覆盖」不会丢东西。
- 顺手把颜色对齐到原版 16 色调色板：像素工坊保存时会因为半透明预乘往返把
  RGB 抖动 ±1（例如 255,154,0），这里扣回去，保证是纯色。
- 只写 assets/pet/*.png，不动 pack.json；改完别再跑 tools/gen_assets.py。
"""
import json
import os
import shutil
import sys
import time

from PIL import Image

NEEDS = {'idle': 4, 'thinking': 3, 'typing': 4, 'happy': 2, 'sleeping': 2, 'error': 2, 'notification': 2}
FRAME = 256
BASELINE = 192
ANCHOR_X = 160
SRC_DEFAULT = r'D:\MCModDev\tools\pixel_workshop\scratch\rainbow-cat'

# 原版 16 色（7 个猫身色 + 6 个彩虹色 + 3 个道具色）
PALETTE = [
    (0, 0, 0), (255, 153, 255), (255, 51, 153), (255, 204, 153),
    (255, 153, 153), (153, 153, 153), (255, 255, 255),
    (255, 0, 0), (255, 153, 0), (255, 255, 0), (51, 255, 0), (0, 153, 255), (102, 51, 255),
    (240, 60, 60), (240, 65, 107), (255, 210, 51), (46, 111, 181),
]
SNAP_TOL = 6          # 单通道差 ≤6 才认为是编码抖动，扣回最近的调色板色


def snap_colors(img):
    """把编码抖动出来的 ±1 色差扣回调色板；返回改了多少像素。"""
    px = img.load()
    fixed = 0
    for y in range(img.height):
        for x in range(img.width):
            r, g, b, a = px[x, y]
            if a == 0:
                continue
            best = min(PALETTE, key=lambda c: (c[0] - r) ** 2 + (c[1] - g) ** 2 + (c[2] - b) ** 2)
            if (r, g, b) == best:
                continue
            if max(abs(best[0] - r), abs(best[1] - g), abs(best[2] - b)) <= SNAP_TOL:
                px[x, y] = (best[0], best[1], best[2], a)
                fixed += 1
    return fixed


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    src = sys.argv[1] if len(sys.argv) > 1 else SRC_DEFAULT
    out = os.path.join(here, '..', 'assets', 'pet')
    backup_root = os.path.join(here, '_pet_backups')
    if not os.path.isdir(src):
        raise SystemExit('源目录不存在：%s' % src)

    layout = None
    lp = os.path.join(src, '_layout.json')
    if os.path.isfile(lp):
        layout = json.load(open(lp, encoding='utf-8'))

    stamp = time.strftime('%Y%m%d_%H%M%S')
    total_snap = 0
    changed = []

    for name, count in NEEDS.items():
        path = os.path.join(src, name + '.png')
        if not os.path.isfile(path):
            raise SystemExit('缺文件：%s' % path)
        im = Image.open(path).convert('RGBA')
        total_snap += snap_colors(im)
        if im.width % count:
            raise SystemExit('%s 宽 %d 不能被帧数 %d 整除' % (name, im.width, count))
        fw = im.width // count
        fh = im.height
        sheet = Image.new('RGBA', (FRAME * count, FRAME), (0, 0, 0, 0))
        for i in range(count):
            cell_img = im.crop((fw * i, 0, fw * (i + 1), fh))
            if layout and (fw, fh) == (layout['gw'], layout['gh']):
                s = layout['scale']
                cell = Image.new('RGBA', (FRAME, FRAME), (0, 0, 0, 0))
                cell.paste(cell_img.resize((fw * s, fh * s), Image.NEAREST), (layout['x'], layout['y']))
            else:
                s = max(1, min(FRAME // fw, FRAME // fh))
                f = cell_img.resize((fw * s, fh * s), Image.NEAREST)
                cell = Image.new('RGBA', (FRAME, FRAME), (0, 0, 0, 0))
                cell.paste(f, (ANCHOR_X - f.width // 2, BASELINE - f.height))

            # 站位自检：平帧脚底 192，浮起帧（bob）整体上移 1 格 = 188，其余算越界
            box = cell.getbbox()
            if box is None:
                raise SystemExit('%s 第 %d 帧是空的' % (name, i))
            if box[3] not in (BASELINE, BASELINE - (layout['scale'] if layout else 4)):
                raise SystemExit('%s 第 %d 帧脚底 y=%d，既不是 %d（平帧）也不是 %d（浮起帧）'
                                 % (name, i, box[3], BASELINE, BASELINE - 4))
            sheet.paste(cell, (FRAME * i, 0))

        target = os.path.join(out, name + '.png')
        if os.path.isfile(target):
            old = Image.open(target).convert('RGBA')
            if old.size != sheet.size or old.tobytes() != sheet.tobytes():
                os.makedirs(os.path.join(backup_root, stamp), exist_ok=True)
                shutil.copy2(target, os.path.join(backup_root, stamp, name + '.png'))
                changed.append(name)
        sheet.save(target)
        print('%-16s %d 帧  <- %dx%d' % (name + '.png', count, fw, fh))

    print('调色板对齐：修了 %d 个抖动像素' % total_snap)
    print('备份目录：%s' % (os.path.join(backup_root, stamp) if changed else '（本次没有文件内容变化，未备份）'))
    print('已写回 assets/pet/，pack.json 未改。')


if __name__ == '__main__':
    main()
