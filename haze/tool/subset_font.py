"""把 Noto Sans SC 可变字体裁剪成 App 实际用得到的字符集。

为什么要裁：完整可变中文字体 17 MB，而 App 是纯中文界面，用字范围有限。
GB2312 覆盖 6763 个常用汉字 + 常用符号，足够 UI 与文件名显示；
再把 ASCII、中文标点、以及界面上真用到的少数符号补进去。
"""

from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

SRC = Path(r"D:\AI\APP\haze\assets\fonts\NotoSansSC-vf.ttf")
DST = Path(r"D:\AI\APP\haze\assets\fonts\NotoSansSC-subset.ttf")
CHARS = Path(r"D:\AI\APP\.charset.txt")


def gb2312_chars() -> set[str]:
    """GB2312 的全部字符（含一级二级汉字与符号区）。"""
    out: set[str] = set()
    for hi in range(0xA1, 0xF8):
        for lo in range(0xA1, 0xFF):
            try:
                out.add(bytes([hi, lo]).decode("gb2312"))
            except UnicodeDecodeError:
                continue
    return out


EXTRA = (
    "".join(chr(c) for c in range(0x20, 0x7F))          # ASCII 可打印
    + "·—–…“”‘’《》〈〉「」『』【】（）〔〕"
    + "、。，；：？！︰‥"
    + "①②③④⑤⑥⑦⑧⑨⑩"
    + "×÷±≈≠≤≥∞°℃‰"
    + "▶◀■□●○◆◇★☆♡♥"
    + "０１２３４５６７８９"
    + "ｱｲｳ"                                              # 极少量的假名占位
)

ALL = sorted(gb2312_chars() | set(EXTRA))
CHARS.write_text("".join(ALL), encoding="utf-8")

print(f"chars: {len(ALL)}")
before = SRC.stat().st_size / 1048576

opts = subset.Options()
opts.hinting = True
opts.layout_features = ["*"]
opts.name_IDs = ["*"]
opts.name_legacy = True
opts.notdef_outline = True
opts.recalc_bounds = True
opts.drop_tables += ["FFTM"]

font = TTFont(SRC)
sub = subset.Subsetter(options=opts)
sub.populate(text="".join(ALL))
sub.subset(font)
font.save(DST)
font.close()

after = DST.stat().st_size / 1048576
print(f"subset done: {before:.2f} MB -> {after:.2f} MB")

# 抽查：确保关键字符仍在 cmap 里
check = TTFont(DST)
cmap = check.getBestCmap()
for ch in "视频音乐播放列表搜索设置关于继续我的收藏浏览文件夹":
    if ord(ch) not in cmap:
        print(f"MISSING: {ch}")
print("glyphs:", len(cmap))
check.close()
