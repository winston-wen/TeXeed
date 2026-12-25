#!/usr/bin/env python3
"""Convert Mozilla Twemoji v0.7.0's color layers to COLRv1 for Core Text.

Requires fonttools==4.61.1. Input is Twemoji.Mozilla.ttf from the Mozilla
release. Glyph outlines, layer order, palette and shaping tables are retained.
"""

import argparse
from hashlib import sha256
from pathlib import Path

from fontTools.colorLib.builder import buildCOLR
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable
from fontTools.ttLib.tables.otTables import PaintFormat


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if sha256(args.input.read_bytes()).hexdigest() != "6d90152ee0d29e82fe2a87793af5aa4b7ad13e6538360889e141e81ed299ee8e":
        parser.error("expected the unmodified v0.7.0 release font")

    font = TTFont(args.input, recalcTimestamp=False)
    records = font["COLR"].ColorLayers
    font["COLR"] = buildCOLR({
        base: {
            "Format": PaintFormat.PaintColrLayers,
            "Layers": [{
                "Format": PaintFormat.PaintGlyph,
                "Glyph": layer.name,
                "Paint": {"Format": PaintFormat.PaintSolid, "PaletteIndex": layer.colorID, "Alpha": 1.0},
            } for layer in layers],
        }
        for base, layers in records.items()
    }, version=1, glyphMap=font.getReverseGlyphMap())

    # Bind explicit emoji presentation to the existing color glyph. The old
    # cmap otherwise leaves a separate fallback glyph for FE0F in Core Text.
    variation = CmapSubtable.newSubtable(14)
    variation.platformID, variation.platEncID, variation.language = 0, 5, 255
    variation.cmap = {}
    variation.uvsDict = {0xFE0F: [(cp, glyph) for cp, glyph in sorted(font.getBestCmap().items()) if glyph in records]}
    assert not any(table.format == 14 for table in font["cmap"].tables)
    font["cmap"].tables.append(variation)

    names = {1: "TeXeed Twemoji Vector", 3: "TeXeedTwemojiVector-0.7.0", 4: "TeXeed Twemoji Vector",
             6: "TeXeedTwemojiVector", 16: "TeXeed Twemoji Vector"}
    for record in font["name"].names:
        if record.nameID in names:
            record.string = names[record.nameID]
    font.save(args.output)


if __name__ == "__main__":
    main()
