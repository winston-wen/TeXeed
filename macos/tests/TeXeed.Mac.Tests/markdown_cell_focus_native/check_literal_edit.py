#!/usr/bin/env python3
"""Compare the optimized literal splice with full Markdig validation."""

import argparse
from ctypes import CDLL, POINTER, byref, c_int32, c_uint16, c_void_p, string_at
import json
from pathlib import Path
import random
from statistics import median
from time import perf_counter


class MarkdownEdit:
    def __init__(self, path):
        engine = CDLL(str(path.resolve()))
        utf16 = POINTER(c_uint16)
        length = POINTER(c_int32)
        self.edit = engine.texeed_markdown_edit_known_cell
        self.edit.argtypes = [utf16, c_int32, utf16, c_int32, c_int32, c_int32, c_int32, utf16, c_int32, length]
        self.edit.restype = c_void_p
        self.cells = engine.texeed_markdown_table_cells
        self.cells.argtypes = [utf16, c_int32, length]
        self.cells.restype = c_void_p
        self.free = engine.texeed_markdown_free
        self.free.argtypes = [c_void_p]
        self.free.restype = None

    @staticmethod
    def text(value):
        encoded = value.encode("utf-16-le")
        return (c_uint16 * (len(encoded) // 2)).from_buffer_copy(encoded)

    def read(self, operation, *args):
        length = c_int32()
        output = operation(*args, byref(length))
        if output is None:
            return length.value, None
        try:
            return length.value, json.loads(string_at(output, length.value))
        finally:
            self.free(output)

    def apply(self, source, row, column, columns, previous, value):
        return self.read(self.edit, source, len(source), value, len(value), row, column, columns, previous, len(previous))


def cases(engine):
    randomizer = random.Random(39293)
    plain = ["A11", "山河", "β42", "Ꭰ", "Ϋ", "Édit", "๑๒๓", "９９", "00", "ab32"]
    syntax = ["a|b", "x\\", "a\u0301", "🧪", "$x_2$", "[a](b)", "", "  42\t", "one\r\ntwo", "*e*", "with spaces"]
    tests = 0
    for iteration in range(400):
        columns = randomizer.randint(2, 9)
        line_break = randomizer.choice(("\r\n", "\n", "\r"))

        def line(cells):
            return "| " + " | ".join(cells) + " |"

        padding = [" " * i for i in range(4)]
        body = []
        for _ in range(randomizer.randint(1, 24)):
            pool = plain if iteration % 2 == 0 else plain + [r"x\|y", "$x+y$", "`z`", "*strong*", "has space"]
            items = randomizer.choices(pool, k=columns)
            if iteration % 9 == 0:
                items = items[:randomizer.randint(1, columns)]
            body.append(line(items) + randomizer.choice(padding))
        source = engine.text(line_break.join([line(plain[:columns]), line(["---"] * columns)] + body))
        _, rows = engine.read(engine.cells, source, len(source))
        if not rows:
            continue
        for _ in range(16):
            row = randomizer.randrange(len(rows))
            column = randomizer.randrange(columns)
            previous = engine.text(rows[row][column]["text"])
            replacement = engine.text(randomizer.choice(plain + syntax))
            canonical = engine.apply(source, row, column, 0, previous, replacement)
            fast = engine.apply(source, row, column, columns, previous, replacement)
            assert canonical == fast, (iteration, row, column, canonical, fast)
            tests += 1
    assert tests >= 4000
    return tests


def wide_medians(engine):
    rows = "| row | $a+x$ | Extra |\r\n" * 1000
    source = engine.text("| A | B | C |\r\n| --- | --- | --- |\r\n| A11 | Alpha | Extra |\r\n" + rows)
    result = {}
    for label, columns in (("canonical", 0), ("literal", 3)):
        samples = []
        for _ in range(17):
            started = perf_counter()
            engine.apply(source, 1, 0, columns, engine.text("A11"), engine.text("已"))
            samples.append((perf_counter() - started) * 1000)
        result[label] = median(samples[1:])
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    args = parser.parse_args()
    engine = MarkdownEdit(args.compiler)
    print(json.dumps({"matchingPatches": cases(engine), "hotWideMedianMS": wide_medians(engine)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
