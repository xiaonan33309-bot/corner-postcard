"""Build App/Resources/Fonts/CornerKai.ttf from LXGW WenKai Screen (SIL OFL 1.1).

The full font is 26 MB. The app keeps every common CJK ideograph (U+4E00-9FFF), kana, the 2,350 modern Hangul
syllables of KS X 1001, Latin and symbols, and drops the rare extension blocks (A, B and later, compatibility
ideographs, Yi) and rare Hangul syllables; iOS draws any dropped character in the system font. The OFL makes
a subset a Modified Version, and "LXGW" / "霞鹜" are Reserved Font Names, so the subset is renamed Corner Kai.

    pip install fonttools
    python3 ci/subset_kai_font.py LXGWWenKaiScreen.ttf App/Resources/Fonts/CornerKai.ttf

Source: https://github.com/lxgw/LxgwWenKai-Screen/releases (LXGWWenKaiScreen.ttf).
"""
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

FAMILY = "Corner Kai"
FAMILY_ZH = "街角楷体"
POSTSCRIPT = "CornerKai"


def modern_hangul():
    """The Hangul syllables of KS X 1001 (EUC-KR rows 0xB0-0xC8)."""
    found = set()
    for first in range(0xB0, 0xC9):
        for second in range(0xA1, 0xFF):
            try:
                found.add(ord(bytes([first, second]).decode("euc_kr")))
            except UnicodeDecodeError:
                pass
    return found


def main(source, target):
    characters = set(TTFont(source).getBestCmap())
    dropped = (set(range(0x3400, 0x4DC0)) | set(range(0x20000, 0x110000)) | set(range(0xF900, 0xFB00))
               | set(range(0xA000, 0xA4D0)) | (set(range(0xAC00, 0xD7A4)) - modern_hangul()))
    options = subset.Options()
    options.layout_features = ["*"]
    options.name_IDs = ["*"]
    options.name_languages = ["*"]
    options.notdef_outline = True
    options.hinting = True
    options.glyph_names = False
    font = TTFont(source)
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=characters - dropped)
    subsetter.subset(font)
    names = font["name"]
    for record in list(names.names):
        if record.nameID in (1, 4, 16, 18, 21):
            record.string = FAMILY_ZH if record.langID == 2052 and record.platformID == 3 else FAMILY
        elif record.nameID == 3:
            record.string = f"{FAMILY}:subset of LXGW WenKai Screen"
        elif record.nameID == 6:
            record.string = POSTSCRIPT
    font.save(target)


if __name__ == "__main__":
    main(*sys.argv[1:3])
