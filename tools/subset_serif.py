"""把首页诗句用到的字从 Noto Serif CJK SC 里抽出来，打成很小的字体文件。
诗句库（lib/chat/slogans.dart）改了以后重跑一次：
  python tools/subset_serif.py <NotoSerifCJK-Regular.ttc 路径>
字体是 SIL OFL 1.1 授权，可以随 App 分发（许可见 assets/fonts/OFL.txt）。"""
import re, sys, io
from fontTools.ttLib import TTCollection
from fontTools import subset

src = sys.argv[1]
text = open('lib/chat/slogans.dart', encoding='utf-8').read()
chars = set(''.join(re.findall(r"'([^']*)'", text))) | set('— ，。？！、·「」')
font = TTCollection(src).fonts[2]  # 2 = SC 简体
buf = io.BytesIO(); font.save(buf); buf.seek(0)
from fontTools.ttLib import TTFont
f = TTFont(buf)
opt = subset.Options(); opt.name_IDs = ['*']; opt.layout_features = ['*']
s = subset.Subsetter(opt); s.populate(text=''.join(sorted(chars))); s.subset(f)
f.save('assets/fonts/PoemSerif.otf')
print(len(chars), 'chars')
