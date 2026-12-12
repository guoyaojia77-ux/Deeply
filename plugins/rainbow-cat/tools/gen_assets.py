"""生成彩虹猫插件的全部像素素材（原创形象：灰白小猫 + 彩虹围巾 + 彩虹尾迹）。
用法：python tools/gen_assets.py   （在 plugins/rainbow-cat 目录下跑）
所有图都是先画小像素格，再按整数倍最近邻放大，保证像素边缘锐利。"""
import json, os
from PIL import Image

OUT = os.path.join(os.path.dirname(__file__), '..', 'assets')
RAINBOW = ['#FF3B4E', '#FF9A2E', '#FFE14A', '#4CD964', '#3EA7FF', '#8E5BFF']
PAL = {
    '.': None, 'k': '#22192E', 'w': '#F7F4FF', 'g': '#C9C3DA', 'd': '#9A92B3',
    'p': '#FF8FB8', 'e': '#22192E', 'h': '#FFFFFF', 'y': '#FFE14A',
    'r': RAINBOW[0], 'o': RAINBOW[1], 'l': RAINBOW[2], 'n': RAINBOW[3], 'b': RAINBOW[4], 'v': RAINBOW[5],
}

def hexc(c):
    c = c.lstrip('#'); return tuple(int(c[i:i+2], 16) for i in (0, 2, 4)) + (255,)

def grid(rows, scale, size=None):
    h, w = len(rows), max(len(r) for r in rows)
    im = Image.new('RGBA', size or (w, h), (0, 0, 0, 0))
    for y, row in enumerate(rows):
        for x, ch in enumerate(row):
            c = PAL.get(ch)
            if c: im.putpixel((x, y), hexc(c))
    return im.resize((im.width * scale, im.height * scale), Image.NEAREST)

# ── 猫：32×32 画布，猫身在右，彩虹尾迹在左 ──
CAT = {
 'open': [
  "................................",
  "................................",
  "................................",
  "................................",
  "................................",
  "................................",
  "..................k.......k.....",
  ".................kwk.....kwk....",
  ".................kwpk...kpwk....",
  "................kwwwwkkkwwwwk...",
  "................kwwwwwwwwwwwk...",
  "...............kwwwwwwwwwwwwwk..",
  "...............kwwekwwwwwekwwk..",
  "...............kwwekwwwwwekwwk..",
  "...............kwpwwwwkwwwwpwk..",
  "................kwwwwkwkwwwwk...",
  ".................krroollnnbbk...",
  "................kgrroollnnbbgk..",
  "...............kgwwwwwwwwwwwwgk.",
  "...............kgwwwwwwwwwwwwgk.",
  "...............kgwwwwwwwwwwwwgk.",
  "...............kgwwwwwwwwwwwwgk.",
  "................kwwkwwwwwwkwwk..",
  "................kkk.kkkkkk.kkk..",
  "................................",
 ],
}
def cat_frame(eyes='open', trail_phase=0, bob=0, extra=None):
    rows = [list(r) for r in CAT['open']]
    if eyes == 'closed':
        for y in (12, 13):
            rows[y] = list(''.join(rows[y]).replace('ek', 'wk'))
        rows[13] = list("...............kwkkkwwwwwkkkwwk..")[:32]
    if eyes == 'x':
        rows[12] = list("...............kwkwkwwwwkwkwwwk..")[:32]
        rows[13] = list("...............kwwkwwwwwwkwwwwk..")[:32]
    if eyes == 'happy':
        rows[12] = list("...............kwkwkwwwwkwkwwwk..")[:32]
        rows[13] = list("...............kwwwwwwwwwwwwwwk..")[:32]
    im = Image.new('RGBA', (32, 32), (0, 0, 0, 0))
    # 彩虹尾迹：6 条 1px 色带，按相位上下波动
    for i, c in enumerate(RAINBOW):
        for x in range(0, 16):
            wave = 1 if ((x // 3) + trail_phase) % 2 else 0
            y = 15 + i + wave
            im.putpixel((x, y), hexc(c))
    for y, row in enumerate(rows):
        for x, ch in enumerate(row):
            c = PAL.get(ch)
            if c and 0 <= y + bob < 32: im.putpixel((x, y + bob), hexc(c))
    if extra:
        for (x, y, c) in extra: im.putpixel((x, y), hexc(c))
    return im.resize((256, 256), Image.NEAREST)

def sheet(name, frames):
    s = Image.new('RGBA', (256 * len(frames), 256), (0, 0, 0, 0))
    for i, f in enumerate(frames): s.paste(f, (256 * i, 0))
    s.save(os.path.join(OUT, 'pet', name + '.png'))

def dots(n):  # 思考气泡
    return [(26 + i * 2, 4, '#FFFFFF') for i in range(n)]
def zzz():
    return [(27, 3, '#3EA7FF'), (28, 3, '#3EA7FF'), (28, 4, '#3EA7FF'), (27, 5, '#3EA7FF'), (28, 5, '#3EA7FF')]
def heart():
    return [(27, 3, '#FF3B4E'), (29, 3, '#FF3B4E'), (26, 4, '#FF3B4E'), (27, 4, '#FF3B4E'), (28, 4, '#FF3B4E'),
            (29, 4, '#FF3B4E'), (30, 4, '#FF3B4E'), (27, 5, '#FF3B4E'), (28, 5, '#FF3B4E'), (29, 5, '#FF3B4E'), (28, 6, '#FF3B4E')]
def bang():
    return [(28, 2, '#FFE14A'), (28, 3, '#FFE14A'), (28, 4, '#FFE14A'), (28, 6, '#FFE14A')]

os.makedirs(os.path.join(OUT, 'pet'), exist_ok=True)
sheet('idle', [cat_frame(trail_phase=0), cat_frame(trail_phase=1, bob=1), cat_frame(trail_phase=0), cat_frame(eyes='closed')])
sheet('thinking', [cat_frame(extra=dots(1)), cat_frame(trail_phase=1, extra=dots(2)), cat_frame(extra=dots(3))])
sheet('typing', [cat_frame(trail_phase=0), cat_frame(trail_phase=1, bob=1), cat_frame(trail_phase=0, bob=0), cat_frame(trail_phase=1, bob=1)])
sheet('happy', [cat_frame(eyes='happy', extra=heart()), cat_frame(eyes='happy', bob=1, trail_phase=1, extra=heart())])
sheet('sleeping', [cat_frame(eyes='closed', extra=zzz()), cat_frame(eyes='closed', bob=1, extra=zzz())])
sheet('error', [cat_frame(eyes='x'), cat_frame(eyes='x', bob=1)])
sheet('notification', [cat_frame(extra=bang()), cat_frame(bob=1, extra=bang())])

def anim(sheet_name, n, ms, loop=True):
    return {'sheet': sheet_name + '.png', 'frameW': 256, 'frameH': 256, 'cols': n, 'loop': loop, 'loopFrom': 0,
            'frames': [{'i': i, 'ms': ms} for i in range(n)]}
pack = {
  'schema': 1, 'id': 'rainbow-cat', 'name': '彩虹猫', 'author': 'Deeply 原创（彩虹猫主题插件）',
  'license': '原创像素形象，随彩虹猫插件分发', 'description': '围着彩虹围巾、拖着彩虹尾巴的像素小猫。',
  'pixelArt': True, 'canvas': {'w': 256, 'h': 256}, 'anchor': {'x': 160.0, 'baseline': 192},
  'perch': {'line': 0.55}, 'display': {'scale': 1.2},
  'moods': {'平静': 'idle', '开心': 'happy', '害羞': 'happy', '生气': 'error', '难过': 'sleeping', '困了': 'sleeping', '惊讶': 'notification'},
  'states': {'发呆': 'idle', '思考中': 'thinking', '回复中': 'typing', '回复完成': 'happy', '等你回应': 'notification', '出错': 'error', '睡着': 'sleeping', '被戳': 'happy'},
  'animations': {
    'idle': anim('idle', 4, 450), 'thinking': anim('thinking', 3, 300), 'typing': anim('typing', 4, 120),
    'happy': anim('happy', 2, 300), 'sleeping': anim('sleeping', 2, 900), 'error': anim('error', 2, 400),
    'notification': anim('notification', 2, 260),
  },
}
json.dump(pack, open(os.path.join(OUT, 'pet', 'pack.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

# ── 图标：12×12 像素格，放大到 48px ──
ICONS = {
 'menu':     ["............", "............", ".kkkkkkkkkk.", ".krrrrrrrrk.", ".kkkkkkkkkk.", "............", ".kkkkkkkkkk.", ".kllllllllk.", ".kkkkkkkkkk.", "............", ".kkkkkkk....", ".kbbbbbk...."],
 'plus':     ["............", "....kkkk....", "....krrk....", "....kook....", ".kkkkllkkkk.", ".krolllnnbk.", ".krolllnnbk.", ".kkkknnkkkk.", "....kbbk....", "....kvvk....", "....kkkk....", "............"],
 'settings': ["....kkkk....", "..kkkllkkk..", ".kkllllllkk.", ".kllkkkkllk.", "kkllk..kllkk", "kllk....kllk", "kllk....kllk", "kkllk..kllkk", ".kllkkkkllk.", ".kkllllllkk.", "..kkkllkkk..", "....kkkk...."],
 'image':    ["kkkkkkkkkkkk", "kwwwwwwwwwwk", "kwwwwwwwylwk", "kwwwwwwwllwk", "kwwwkwwwwwwk", "kwwknkwwwwwk", "kwknnnkwkwwk", "kknnnnnknkwk", "knnnnnnnnnkk", "knnnnnnnnnnk", "kkkkkkkkkkkk", "............"],
 'send':     [".....kk.....", "....krrk....", "...kroork...", "..kroollrk..", ".kkkollkkkk.", "....klnk....", "....knnk....", "....knbk....", "....kbbk....", "....kbvk....", "....kkkk....", "............"],
 'back':     ["............", ".....k......", "....kk......", "...krkkkkkk.", "..krroollnk.", ".krroollnnbk", "..krroollnk.", "...krkkkkkk.", "....kk......", ".....k......", "............", "............"],
 'search':   ["..kkkk......", ".kbbbbk.....", "kbwwwwbk....", "kbwwwwbk....", "kbwwwwbk....", "kbwwwwbk....", ".kbbbbkk....", "..kkkkrrk...", "......krrk..", ".......krrk.", "........kk..", "............"],
 'web':      ["...kkkkkk...", "..kbbnnbbk..", ".kbnnbbnnbk.", "kbbnbbbbnbbk", "knnnnnnnnnnk", "kbbnbbbbnbbk", "kbbnbbbbnbbk", "knnnnnnnnnnk", "kbbnbbbbnbbk", ".kbnnbbnnbk.", "..kbbnnbbk..", "...kkkkkk..."],
 'pet':      ["............", ".k.......k..", ".kwk.....kwk", ".kwpk...kpwk", "kwwwwkkkwwwk", "kwwwwwwwwwwk", "kwekwwwwekwk", "kwwwwkkwwwwk", ".kwwwwwwwwk.", "..krrollnk..", "...kkkkkk...", "............"],
 'plugins':  ["....kkk.....", "....krk.....", ".kkkkrkkkk..", ".kooooooook.", ".kollllllok.", "kkolllllloк.".replace('к','k'), "krolllllloк".replace('к','k') + ".", "kkolllllook.", ".kooooooook.", ".kkkkkkkkkk.", "............", "............"],
 'memory':   [".kkkkkkkkk..", ".kvvvvvvvk..", ".kvwwwwwvk..", ".kvwkkkwvk..", ".kvwwwwwvk..", ".kvwkkwwvk..", ".kvwwwwwvk..", ".kvvvvvvvk..", ".kvvk.kvvk..", ".kvk...kvk..", ".kk.....kk..", "............"],
 'story':    ["............", "kkkkk.kkkkkk", "kwwwkkkwwwwk", "kwrrwkwwbbwk", "kwwwwkwwwwwk", "kwoowkwnnwwk", "kwwwwkwwwwwk", "kwllwkwvvwwk", "kwwwwkwwwwwk", "kkkkkkkkkkkk", "............", "............"],
 'chat':     ["............", ".kkkkkkkkkk.", ".kwwwwwwwwk.", ".kwrwowlwwk.", ".kwwwwwwwwk.", ".kwnwbwvwwk.", ".kwwwwwwwwk.", ".kkkwkkkkkk.", "...kwk......", "...kk.......", "............", "............"],
 'delete':   ["....kkkk....", ".kkkkkkkkkk.", "..kwwwwwwk..", "..kwrwwrwk..", "..kwrwwrwk..", "..kwrwwrwk..", "..kwrwwrwk..", "..kwwwwwwk..", "..kkkkkkkk..", "............", "............", "............"],
 'edit':     ["........kk..", ".......kvvk.", "......kbbvk.", ".....knnbk..", "....kllnk...", "...koolk....", "..krrok.....", "..kkrk......", "..kkk.......", "............", "............", "............"],
 'home':     [".....kk.....", "....krrk....", "...krookk...", "..krooollk..", ".kkkkkkkkkk.", "..kwwwwwwk..", "..kwbbwwwk..", "..kwbbwnnk..", "..kwwwwnnk..", "..kkkkkkkk..", "............", "............"],
 'stop':     ["............", "............", "..kkkkkkkk..", "..krrrrrrk..", "..krrrrrrk..", "..krrrrrrk..", "..krrrrrrk..", "..krrrrrrk..", "..kkkkkkkk..", "............", "............", "............"],
 'folder':   ["............", ".kkkk.......", ".kllkkkkkkk.", ".kllllllllk.", ".kkkkkkkkkk.", ".kolllllllk.", ".kolllllllk.", ".kolllllllk.", ".kkkkkkkkkk.", "............", "............", "............"],
}
os.makedirs(os.path.join(OUT, 'icons'), exist_ok=True)
for name, rows in ICONS.items():
    rows = [r[:12].ljust(12, '.') for r in rows]
    grid(rows, 4).save(os.path.join(OUT, 'icons', name + '.png'))

# ── 壁纸：深海军蓝像素夜空 + 十字闪星 + 底部彩虹，90×195 放大 4 倍 ──
import random
random.seed(7)
W, H = 90, 195
wall = Image.new('RGBA', (W, H), hexc('#0F4D8A'))
def sparkle(x, y, big):
    pts = [(0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)]
    if big: pts += [(2, 0), (-2, 0), (0, 2), (0, -2)]
    for dx, dy in pts:
        if 0 <= x + dx < W and 0 <= y + dy < H: wall.putpixel((x + dx, y + dy), hexc('#FFFFFF'))
for _ in range(14):
    sparkle(random.randrange(3, W - 3), random.randrange(3, 140), random.random() < .4)
for _ in range(40):
    wall.putpixel((random.randrange(W), random.randrange(H)), hexc('#FFFFFF'))
for i, c in enumerate(RAINBOW):
    for x in range(W):
        y = 160 + i * 2 + (1 if (x // 6) % 2 else 0)
        for dy in range(2): wall.putpixel((x, y + dy), hexc(c))
wall.resize((W * 4, H * 4), Image.NEAREST).save(os.path.join(OUT, 'wallpaper.png'))

# ── 侧边栏平铺底纹：16×16 星点格 ──
tile = Image.new('RGBA', (16, 16), hexc('#0F4D8A'))
for (x, y, c) in [(3, 3, '#FFE14A'), (11, 6, '#FFFFFF'), (6, 12, '#8E5BFF'), (13, 13, '#3EA7FF')]:
    tile.putpixel((x, y), hexc(c))
tile.resize((64, 64), Image.NEAREST).save(os.path.join(OUT, 'drawer-tile.png'))
print('ok', len(ICONS), 'icons')
