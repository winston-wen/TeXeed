#!/usr/bin/env python3
"""Bind emoji presentation to the monochrome Noto outline for quotations."""

import argparse
from hashlib import sha256
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if sha256(args.input.read_bytes()).hexdigest() != "de6c18832938afc99caf132b39d6a30a19bac7f2e812e28db2535b4608d27551":
        parser.error("expected the Google Fonts 8b0a1d0f Noto Emoji source font")
    font = TTFont(args.input, recalcTimestamp=False)
    cmap = font.getBestCmap()
    variation = CmapSubtable.newSubtable(14)
    variation.platformID, variation.platEncID, variation.language = 0, 5, 255
    variation.cmap = {}
    variation.uvsDict = {0xFE0F: [
        (code, glyph) for code, glyph in sorted(cmap.items())
        if code >= 0x2000 or code in (0x00A9, 0x00AE)
    ]}
    assert not any(table.format == 14 for table in font["cmap"].tables)
    font["cmap"].tables.append(variation)
    for record in font["name"].names:
        if record.nameID in (1, 3, 4, 6, 16, 25) or record.nameID >= 256:
            old = record.toUnicode()
            record.string = old.replace("Noto Emoji", "TeXeed Emoji Preview").replace("NotoEmoji", "TeXeedEmojiPreview")
    font.save(args.output)


if __name__ == "__main__":
    main()
