#!/usr/bin/env python3
"""Measure AppKit selection screenshots in sRGB and compare with the KUMA reference."""

import argparse
from collections import Counter
import json
from pathlib import Path
import struct
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REFERENCE = HERE.parents[1] / "performance-baselines/macos-ai-selection-paint-20261209/windows.json"
SRGB = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"


def pixels(path, converted):
    target = converted / (path.stem + ".bmp")
    subprocess.run(["sips", "-m", SRGB, "-s", "format", "bmp", path, "-o", target],
                   check=True, stdout=subprocess.DEVNULL)
    data = target.read_bytes()
    signature, _, _, _, start, _, width, height, _, depth, _ = struct.unpack_from("<2sIHHIIiiHHI", data)
    assert signature == b"BM" and height < 0 and depth == 32, path
    assert struct.unpack_from("<3I", data, 54) == (0xFF0000, 0xFF00, 0xFF), path
    return width, -height, memoryview(data)[start:start + width * -height * 4]


def color(rgb):
    return tuple(bytes.fromhex(rgb.removeprefix("#")))


def sample_changes(directory, name, converted):
    width, height, clear = pixels(directory / f"{name}-clear.png", converted)
    selected = pixels(directory / f"{name}-selected.png", converted)[2]
    assert pixels(directory / f"{name}-inactive.png", converted)[2] == clear, name
    transitions = Counter()
    bands = []
    for y in range(height):
        start = (y * width) * 4
        if clear[start:start + width * 4] == selected[start:start + width * 4]:
            continue
        changed = []
        for x in range(width):
            i = start + x * 4
            before, after = clear[i:i + 3], selected[i:i + 3]
            if before != after:
                changed.append(x)
                transitions[tuple(before[::-1]), tuple(after[::-1])] += 1
        assert changed, (name, y)
        bands.append((y, changed[0], changed[-1] + 1))
    return bands, transitions, (width, height)


def near(actual, expected, tolerance, label):
    assert abs(actual - expected) <= tolerance, (label, actual, expected)


def expect_transition(transitions, colors, label):
    before, after = map(color, colors)
    assert any(all(abs(a - b) <= 2 for a, b in zip(source + target, before + after))
               for (source, target), count in transitions.items() if count >= 8), label


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sample", type=Path)
    parser.add_argument("--light", action="store_true")
    parser.add_argument("--foreground", action="store_true")
    arguments = parser.parse_args()
    reference = json.loads(REFERENCE.read_text())
    theme = reference["themes"]["github-light-default" if arguments.light else "ristretto"]
    targets = reference["samples"]
    screen = json.loads((arguments.sample / "probe.log").read_text())
    results = {}
    with tempfile.TemporaryDirectory() as folder:
        for name, geometry in screen.items():
            bands, changes, size = sample_changes(arguments.sample, name, Path(folder))
            expect_transition(changes, theme["paper"], name)
            crop = geometry["crop"]
            scale = size[0] / crop[2]
            first, last = bands[0][0], bands[-1][0]
            left, right = min(row[1] for row in bands), max(row[2] for row in bands)
            bounds = [left / scale, first / scale, (right - left) / scale, (last - first + 1) / scale]
            cases = {"plain": (72, targets["ordinaryLineHeightDip"]), "question": (72, 23.4),
                     "inline": (geometry["glyphBox"][2], 24), "display": (485, 32.5),
                     "overflow": (485, 42), "overflow-scrolled": (485, 42)}
            if name in cases:
                for actual, expected in zip(bounds[2:], cases[name]):
                    near(actual, expected, 1, name)
            if name == "plain":
                expect_transition(changes, theme["prose"], name)
                near(geometry["baselines"][0] - crop[1] - bounds[1], 22.24, 0.65, name)
            if name in ("display", "overflow", "overflow-scrolled"):
                expect_transition(changes, theme["formulaNumber"], name)
            if name == "overflow" and not arguments.light:
                expect_transition(changes, theme["overflowTrack"], "scroll track")
                expect_transition(changes, theme["overflowThumb"], "scroll thumb")
            if name == "multiline":
                widths = [targets["crossingFirstPx"]["paint"][2] / 2, 315, 180]
                for baseline, expected_width in zip(geometry["baselines"], widths, strict=True):
                    midpoint = (baseline - crop[1] - 8) * scale
                    y, start, end = min(bands, key=lambda band: abs(band[0] - midpoint))
                    near((end - start) / scale, expected_width, 1, f"{name} at scanline {y}")
            results[name] = {"paint": bounds, "frequentSrgbTransitions": changes.most_common(4)}
    if arguments.foreground:
        for menu, baseline in (("answer-menu", "selected"), ("footer-menu", "clear")):
            assert (arguments.sample / f"plain-{menu}.png").read_bytes() == (arguments.sample / f"plain-{baseline}.png").read_bytes(), menu
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
