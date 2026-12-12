"""画彩虹猫宠物像素图：直接沿用像素工坊里 nyan.png 的原版像素，尾带按它的波纹规律重做。

原图位置：D:\\MCModDev\\tools\\pixel_workshop\\scratch\\nyan\\nyan.png （70×69，1px 一格）
从里面抠出的东西：
    猫身 29×20（含左后方那截灰尾巴），14 色原版调色板，
    彩虹 6 条各 3 行、每 8px 一段、上下错 1px 的交错波纹 —— 这里就照这个规律重画，
    再把深蓝背景和随手点的星星全部丢掉（透明底），尾巴往左做渐隐 + 行波。

用法（在 plugins/rainbow-cat 目录下）：
    python tools/draw_pet.py

输出：
    assets/pet/*.png   7 张 256×256/帧的帧条（给插件用）
    tools/pet_1x/*.png 7 张 45×32/帧的帧条（给像素工坊改）

站位：
    脚底     y = 192（平帧）；浮起帧整体上移 1 格 → 188。彩虹不动，猫身+道具上下浮动
    身体中心 x = 160   ← 披风+脑袋合起来正好落在这一列
放大：整数倍最近邻（5×），无平滑，边缘是硬的。

注意：图做完后不要再跑 tools/gen_assets.py，它会把 assets/pet/ 覆盖回旧的一版。
"""
import io
import os
import shutil
import time

from PIL import Image, ImageDraw, ImageFont

# ── 画布：先在 45×32 的小格子上排点，再整数放大 ──
GW, GH = 54, 32             # 起稿格（左 28 格彩虹 + 右 29 格猫身，比例照原图）
S = 4                       # 放大倍数
FRAME = 256                 # 每帧 256×256
BASELINE = 192              # 脚底 y
PASTE_X = 4                 # 起稿格贴进 256 画布的偏移（猫身中心正好 160）
PASTE_Y = BASELINE - GH * S  # = 32

# ── 原版调色板（数值取自 nyan.png，未调色）──
INK   = (0, 0, 0)
PINK  = (255, 153, 255)
DOT   = (255, 51, 153)
TAN   = (255, 204, 153)
CHEEK = (255, 153, 153)
GRAY  = (153, 153, 153)
WHITE = (255, 255, 255)
RAINBOW = [(255, 0, 0), (255, 153, 0), (255, 255, 0), (51, 255, 0), (0, 153, 255), (102, 51, 255)]

PAL = {'#': INK, 'P': PINK, 'D': DOT, 'T': TAN, 'C': CHEEK, 'G': GRAY, 'W': WHITE}

# ── 猫身：29×20，从 nyan.png 逐像素抠出来的原版（彩虹色已剔除）──
CAT_W, CAT_H = 29, 20
CAT_X, CAT_Y = 25, 12        # 贴进起稿格的位置
CAT = [
    '.....#################.......',  # 0   披风顶
    '....#TTCTTCTTTCTTTTTTT#......',  # 1
    '...#TTCPPPPPPPPPPPPPCTT#.....',  # 2
    '...#TTPPPPPPDPPDPPPPPTT#.....',  # 3
    '...#TPPDPPPPPPPPPPPPPPT#.....',  # 4
    '...#TPPPPPPPPPP##PPDPPC#.##..',  # 5   脑袋右上那一撮
    '...#TPPPPPPPPP#GG#PPPPT##GG#.',  # 6   左耳
    '...#TPPPPPPDPP#GGG#PPPT#GGG#.',  # 7
    '#..#TPPPPPPPPP#GGGG####GGGG#.',  # 8
    '####CPPPDPPPPP#GGGGGGGGGGGG#.',  # 9   灰尾巴
    'GG##TPPPPPPPD#GGGGGGGGGGGGGG#',  # 10
    '##G#TPDPPPPPP#GGGW#GGGGGW#GG#',  # 11  眼白
    '.###TPPPPPPPP#GGG##GGG#G##GG#',  # 12
    '...#TPPPPPDPP#GCCGGGGGGGGGCC#',  # 13  腮红
    '...#TCPDPPPPP#GCCG#GG#GG#GCC#',  # 14  嘴
    '..##TTTPPPPPPP#GGG#######GG#.',  # 15
    '.####TTTTTTTTTT#GGGGGGGGGG#..',  # 16  披风底
    '#GGG######################...',  # 17
    '#GG#.#GG#......#GG#.#GG#.....',  # 18  四条腿
    '###...###.......###..###.....',  # 19
]

def _clean_cat(rows):
    """原版贴图的奶黄边上混了几颗腮红色（#FF9999）的脏点，洗成纯奶黄。
    脑袋上的腮红（第 13/14 行、第 13 列往右那两对 C）要留着。"""
    cheek = {(13, 15), (13, 16), (13, 26), (13, 27),
             (14, 15), (14, 16), (14, 26), (14, 27)}
    out = []
    for cy, row in enumerate(rows):
        chars = list(row)
        for cx, ch in enumerate(chars):
            if ch == 'C' and (cy, cx) not in cheek:
                chars[cx] = 'T'
        out.append(''.join(chars))
    return out


CAT = _clean_cat(CAT)

# 灰尾巴伸出猫身左边的那 4 列（原图 nyan.png 第 18..21 列、第 34..37 行）。
# 早先抠猫身时从第 22 列起抠，尾巴被截掉了一大半，只剩贴着披风的根部 —— 这里补回来。
# 画在猫身左侧（CAT_X-4 起），压在彩虹上面，和原图一样。
TAIL_W = 4
TAIL_ROWS = {8: '.###', 9: '#GGG', 10: '##GG', 11: '..##'}

# 眼睛所在的 3×2 小方块（相对猫身坐标）
EYE_BOX = [(16, 11), (23, 11)]

# ── 彩虹尾巴：6 条 × 3 行，每 8px 一段上下错 1px（原图规律），靠身体那头不透明、往左化掉 ──
TRAIL_LEN = 28
TRAIL_TOP = CAT_Y + 1        # 起稿格第 13 行
BAND_H = 3
WAVE_PERIOD = 16             # 原图：8px 一个台阶，16px 一个循环
WAVE_SEG = 8


class Sheet:
    """起稿格画布。"""

    def __init__(self):
        self.px = {}
        self.oy = 0          # 上下浮动：猫身和头顶道具整体的纵向偏移（彩虹不跟着动）

    def put(self, x, y, color, a=255):
        y += self.oy
        if 0 <= x < GW and 0 <= y < GH:
            self.px[(x, y)] = (color[0], color[1], color[2], max(0, min(255, int(a))))

    def image(self, scale=S):
        im = Image.new('RGBA', (GW, GH), (0, 0, 0, 0))
        for (x, y), c in self.px.items():
            im.putpixel((x, y), c)
        if scale == 1:
            return im
        return im.resize((GW * scale, GH * scale), Image.NEAREST)

    def frame(self):
        """放大后贴进 256×256 画布。"""
        img = self.image()
        canvas = Image.new('RGBA', (FRAME, FRAME), (0, 0, 0, 0))
        canvas.paste(img, (PASTE_X, PASTE_Y))   # 不带 mask：半透明像素原样搬过去，别被 alpha 预乘变暗
        return canvas


def draw_trail(p, shift=0.0):
    span = TRAIL_LEN - 1
    for x in range(TRAIL_LEN):
        t = x / span                                   # 0 最远、1 贴身体
        # 只在最外面 7 格化掉，其余满色 —— 淡太多会像被抠掉尾巴
        alpha = 255 * (0.06 + 0.94 * min(1.0, x / 7.0) ** 0.8)
        seg = (x - 3 + shift) % WAVE_PERIOD
        off = -1 if seg < WAVE_SEG else 0              # 原图的 ±1 交错
        for i, c in enumerate(RAINBOW):
            for k in range(BAND_H):
                p.put(x, TRAIL_TOP + i * BAND_H + k + off, c, alpha)


def draw_cat(p, eyes='open'):
    for cy, row in TAIL_ROWS.items():
        for cx, ch in enumerate(row):
            col = PAL.get(ch)
            if col:
                p.put(CAT_X - TAIL_W + cx, CAT_Y + cy, col)
    for cy, row in enumerate(CAT):
        assert len(row) == CAT_W, row
        for cx, ch in enumerate(row):
            col = PAL.get(ch)
            if col:
                p.put(CAT_X + cx, CAT_Y + cy, col)

    if eyes == 'open':
        return
    for (ex, ey) in EYE_BOX:
        for dy in range(2):
            for dx in range(3):
                p.put(CAT_X + ex + dx, CAT_Y + ey + dy, GRAY)
        if eyes == 'blink':
            for dx in range(3):
                p.put(CAT_X + ex + dx, CAT_Y + ey + 1, INK)
        elif eyes == 'happy':
            p.put(CAT_X + ex + 1, CAT_Y + ey, INK)                    # ^
            p.put(CAT_X + ex, CAT_Y + ey + 1, INK)
            p.put(CAT_X + ex + 2, CAT_Y + ey + 1, INK)
        elif eyes == 'error':
            for dx in range(3):
                p.put(CAT_X + ex + dx, CAT_Y + ey + 1, (240, 60, 60))


# ── 头顶小道具（起稿格坐标）──
BUBBLE = [
    '..#####..',
    '.#WWWWW#.',
    '#WWWWWWW#',
    '#WWWWWWW#',
    '#WWWWWWW#',
    '.#WWWWW#.',
    '..##W##..',
]
HEART = [
    '.##.##.',
    '#RR#RR#',
    '#RRRRR#',
    '#RRRRR#',
    '.#RRR#.',
    '..#R#..',
    '...#...',
]
XSPR = [
    'R#...R',
    '.R#.R#',
    '..#R#.',
    '..#R#.',
    '.R#.R#',
    'R#...R',
]
BANG = [
    '#R#',
    '#R#',
    '#R#',
    '#R#',
    '...',
    '#R#',
]


def blit(p, rows, x0, y0, pal):
    for dy, row in enumerate(rows):
        for dx, ch in enumerate(row):
            c = pal.get(ch)
            if c:
                p.put(x0 + dx, y0 + dy, c)


def prop_bubble(p, n):
    blit(p, BUBBLE, 42, 5, {'#': INK, 'W': WHITE})
    for i in range(n):
        p.put(43 + i * 2, 8, INK)


def prop_heart(p, dy=0):
    blit(p, HEART, 46, 7 + dy, {'#': INK, 'R': (240, 65, 107)})


def prop_x(p, dy=0):
    blit(p, XSPR, 45, 6 + dy, {'#': INK, 'R': (240, 65, 107)})


def prop_bang(p, dy=0):
    blit(p, BANG, 49, 5 + dy, {'#': (255, 210, 51), 'R': (255, 210, 51)})


def prop_z(p, x, y):
    blit(p, ['####', '...R#', '..#R#', '.#R#.', '#R#', '####'], x, y, {'#': (46, 111, 181), 'R': (46, 111, 181)})


BOB = -1   # 浮起时上移 1 格（放大后 4px）；脚底在第 31 行，只能往上浮


def make_frame(shift=0.0, eyes='open', props=(), bob=0):
    p = Sheet()
    draw_trail(p, shift)
    p.oy = bob
    draw_cat(p, eyes)
    for fn in props:
        fn(p)
    return p


def anim_frames():
    step4 = WAVE_PERIOD / 4.0
    step3 = WAVE_PERIOD / 3.0
    # 上下浮动：猫身+道具一起起伏 1 格，彩虹原地波动。
    # 4 帧用 平-浮-浮-平（缓起缓落），2 帧就是一平一浮，3 帧 平-浮-浮。
    up = BOB
    return {
        'idle': [
            make_frame(0 * step4, 'open', bob=0),
            make_frame(1 * step4, 'open', bob=up),
            make_frame(2 * step4, 'open', bob=up),
            make_frame(3 * step4, 'blink', bob=0),
        ],
        'thinking': [
            make_frame(0 * step3, 'open', [lambda p: prop_bubble(p, 1)], bob=0),
            make_frame(1 * step3, 'open', [lambda p: prop_bubble(p, 2)], bob=up),
            make_frame(2 * step3, 'open', [lambda p: prop_bubble(p, 3)], bob=up),
        ],
        'typing': [
            make_frame(0 * step4, 'open', bob=0),
            make_frame(2 * step4, 'open', bob=up),
            make_frame(1 * step4, 'open', bob=0),
            make_frame(3 * step4, 'open', bob=up),
        ],
        'happy': [
            make_frame(0, 'happy', [lambda p: prop_heart(p)], bob=0),
            make_frame(8, 'happy', [lambda p: prop_heart(p, 2)], bob=up),
        ],
        'sleeping': [
            make_frame(0, 'blink', [lambda p: prop_z(p, 48, 8)], bob=0),
            make_frame(8, 'blink', [lambda p: (prop_z(p, 46, 6), prop_z(p, 50, 12))], bob=up),
        ],
        'error': [
            make_frame(0, 'error', [lambda p: prop_x(p)], bob=0),
            make_frame(8, 'error', [lambda p: prop_x(p, 2)], bob=up),
        ],
        'notification': [
            make_frame(0, 'open', [lambda p: prop_bang(p)], bob=0),
            make_frame(8, 'open', [lambda p: prop_bang(p, 2)], bob=up),
        ],
    }


NEEDS = {'idle': 4, 'thinking': 3, 'typing': 4, 'happy': 2, 'sleeping': 2, 'error': 2, 'notification': 2}


def safe_save(path, img, backup_root):
    """目标已存在且内容不同就先把旧文件备份掉 —— 免得覆盖掉像素工坊里手工改的版本。"""
    if os.path.isfile(path):
        old = open(path, 'rb').read()
        buf = io.BytesIO()
        img.save(buf, format='PNG')
        if buf.getvalue() != old:
            stamp = time.strftime('%Y%m%d_%H%M%S')
            dst = os.path.join(backup_root, stamp)
            os.makedirs(dst, exist_ok=True)
            shutil.copy2(path, os.path.join(dst, os.path.basename(path)))
    img.save(path)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, '..', 'assets', 'pet')
    one_x = os.path.join(here, 'pet_1x')
    os.makedirs(out, exist_ok=True)
    os.makedirs(one_x, exist_ok=True)
    backup = os.path.join(here, '_pet_backups')
    frames = anim_frames()

    for name, count in NEEDS.items():
        fs = frames[name]
        if len(fs) != count:
            raise SystemExit('%s 帧数不对：给了 %d，pack.json 要 %d' % (name, len(fs), count))
        big = Image.new('RGBA', (FRAME * count, FRAME), (0, 0, 0, 0))
        small = Image.new('RGBA', (GW * count, GH), (0, 0, 0, 0))
        for i, sheet in enumerate(fs):
            big.paste(sheet.frame(), (FRAME * i, 0))
            small.paste(sheet.image(1), (GW * i, 0))
        safe_save(os.path.join(out, name + '.png'), big, backup)
        safe_save(os.path.join(one_x, name + '.png'), small, backup)
        import json
        json.dump({'gw': GW, 'gh': GH, 'scale': S, 'x': PASTE_X, 'y': PASTE_Y},
                  open(os.path.join(one_x, '_layout.json'), 'w'))
        print('%-16s %d frames  4x %dx%d   1x %dx%d' % (
            name + '.png', count, big.width, big.height, small.width, small.height))

    for name in NEEDS:
        for i, sheet in enumerate(frames[name]):
            f = sheet.frame()
            box = f.getbbox()
            if box is None:
                raise SystemExit('%s frame %d is empty' % (name, i))
            # 平帧脚底落在 192；浮起帧整体上移 BOB 格，脚底在 192+BOB*S
            if box[3] not in (BASELINE, BASELINE + BOB * S):
                raise SystemExit('%s frame %d bottom=%d, expect %d or %d' % (name, i, box[3], BASELINE, BASELINE + BOB * S))
        if frames[name] and frames[name][0].frame().getbbox()[3] != BASELINE:
            raise SystemExit('%s 第 0 帧必须是平帧（脚底 %d）' % (name, BASELINE))
    print('check ok: rest frames bottom y=%d, bob frames y=%d, canvas 256x256 RGBA' % (BASELINE, BASELINE + BOB * S))

    preview(os.path.join(here, '_preview_pet.png'),
            {n: [s.frame() for s in frames[n]] for n in frames})


def preview(path, frames):
    """拼一张检查用的预览图（不属于插件素材，随便删）。"""
    order = ['idle', 'thinking', 'typing', 'happy', 'sleeping', 'error', 'notification']
    pad = 8
    w = max(len(frames[n]) for n in order) * (FRAME + pad) + 130
    h = len(order) * (FRAME + pad) + pad
    im = Image.new('RGBA', (w, h), (0, 52, 102, 255))
    d = ImageDraw.Draw(im)
    try:
        font = ImageFont.truetype('C:/Windows/Fonts/consola.ttf', 22)
    except Exception:
        font = ImageFont.load_default()
    for r, name in enumerate(order):
        y0 = pad + r * (FRAME + pad)
        d.text((10, y0 + 100), name, fill=(255, 255, 255, 255), font=font)
        d.text((10, y0 + 128), '%d f' % len(frames[name]), fill=(170, 210, 255, 255), font=font)
        for i, f in enumerate(frames[name]):
            x0 = 130 + i * (FRAME + pad)
            im.paste(f, (x0, y0), f)
            d.line([(x0, y0 + BASELINE), (x0 + FRAME - 1, y0 + BASELINE)], fill=(80, 220, 255, 160))
            d.line([(x0 + 160, y0), (x0 + 160, y0 + FRAME - 1)], fill=(255, 200, 60, 90))
    im.convert('RGB').save(path)
    print('preview:', path)


if __name__ == '__main__':
    main()
