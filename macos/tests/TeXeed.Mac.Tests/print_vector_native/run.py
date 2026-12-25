#!/usr/bin/env python3
"""Compare native advanced-print artwork with the old raster pipeline."""

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys
import platform
from statistics import median
import subprocess
import tempfile

from pypdf import PdfReader
from pypdf.generic import ContentStream

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
COLORS = ("color", "gray", "mono")
POINTS = [(x, 30) for x in (40, 100, 160, 220, 280, 340, 400, 460)] + [
    (x, 95) for x in (70, 110, 150, 220, 250, 300, 320, 430)
]
INK_BOX = (42, 147, 336, 183)
MONO_NEUTRAL = [0, 0, 0, 0, 255, 255, 255, 255]
TEXT = ("SELECTABLE VECTOR TEXT", "SOURCE IMAGE", "SELECTABLE VECTOR TEXT")


def run(*args):
    return subprocess.check_output(args, cwd=REPO, timeout=90)


def compile_probe(folder, revision=None):
    source = REPO / SOURCES
    flags = ["-D", "VECTOR_PRINT_ARTWORK"]
    label = "candidate"
    if revision:
        label, flags = "baseline", []
        source = folder / "baseline-sources"
        source.mkdir()
        for name in ("PDFPrintDocument.swift", "PDFPrintPlan.swift"):
            (source / name).write_bytes(run("git", "show", mac_history.source(f"{revision}:{SOURCES / name}")))
    target = folder / label
    run("swiftc", "-O", "-parse-as-library", "-module-cache-path", folder / "module-cache", *flags,
        source / "PDFPrintDocument.swift", source / "PDFPrintPlan.swift", HERE / "Probe.swift", "-o", target)
    return target


def objects(pdf, contents, resources, out):
    resources = resources.get_object()
    xobjects = resources.get("/XObject", {}).get_object() if "/XObject" in resources else {}
    for args, op in ContentStream(contents, pdf).operations:
        if op == b"INLINE IMAGE":
            out["inlineImages"] += 1
        elif op in (b"Tj", b"TJ", b"'", b'"'):
            out["textOperators"] += 1
        elif op in (b"c", b"v", b"y"):
            out["curveOperators"] += 1
        elif op == b"Do":
            xobj = xobjects[args[0]].get_object()
            if xobj["/Subtype"] == "/Image":
                out["imageObjects"] += 1
                out[f"{xobj['/Width']}x{xobj['/Height']}"] += 1
            elif xobj["/Subtype"] == "/Form":
                objects(pdf, xobj, xobj.get("/Resources", resources), out)


def structure(path, preview, baseline):
    pdf = PdfReader(path)
    assert len(pdf.pages) == (1 if preview else 3), path
    expected_size = [1920, 1152] if preview else [480, 288]
    result = []
    for i, page in enumerate(pdf.pages):
        assert list(map(float, page.mediabox)) == [0, 0, *expected_size], path
        out = Counter(imageObjects=0, inlineImages=0, textOperators=0, curveOperators=0)
        objects(pdf, page.get_contents(), page["/Resources"], out)
        message = page.extract_text().strip()
        if baseline:
            assert out["imageObjects"] == 1 and not out["textOperators"] and not message, (path, out)
        else:
            assert out["imageObjects"] == (i == 1) and out["inlineImages"] == 0, (path, out)
            assert out["2x2"] == (i == 1), (path, out)  # deliberately embedded source image, not a sheet raster
            assert out["textOperators"] and out["curveOperators"] and message == TEXT[i], (path, out, message)
        result.append({"objects": dict(out), "text": message, "sizePt": expected_size})
    return result


def ppm(path):
    header, size, white, data = path.read_bytes().split(b"\n", 3)
    w, h = map(int, size.split())
    assert header == b"P6" and white == b"255" and len(data) == w * h * 3
    return w, h, data


def poppler_samples(pdf):
    stem = pdf.with_suffix("")
    run("pdftoppm", "-f", "1", "-l", "1", "-singlefile", "-r", "72", pdf, stem)
    rendered = stem.with_suffix(".ppm")
    w, h, data = ppm(rendered)
    scale = w // 480
    assert h == 288 * scale, (pdf, w, h)

    def at(x, y):
        offset = ((h - 1 - y) * w + x) * 3
        return data[offset:offset + 3]

    sample = [list(at(x * scale, y * scale)) for x, y in POINTS]
    x0, y0, x1, y1 = (p * scale for p in INK_BOX)
    ink = sum(max(at(x, y)) < 180 for x in range(x0, x1) for y in range(y0, y1))
    assert ink > 500 * scale ** 2, (pdf, ink)  # operators alone do not prove visible text
    return {"rgb": sample, "darkTextPixels": ink}


def check_colors(rows, label, origin):
    near_neutral = [row[0] for row in rows[:8]]
    if label == "color":
        assert rows[8][0] >= 250 and max(rows[8][1:]) < 5, (origin, rows)
    else:
        assert all(max(row) - min(row) <= 1 for row in rows), (origin, rows)
        if label == "mono":
            # The old page is an encoded image; independent decoders may differ by one level.
            tolerance = 1 if origin[0] == "baseline" else 0
            assert all(abs(a - b) <= tolerance for a, b in zip(near_neutral, MONO_NEUTRAL)), (origin, rows)
            assert all(min(n, 255 - n) <= tolerance for n, _, _ in rows), (origin, rows)
        else:
            assert near_neutral == [0, 64, 126, 127, 128, 129, 191, 255], (origin, rows)


def exercise(binary, folder):
    raw = json.loads(run(binary, folder, "--colors"))
    result = {}
    for label in COLORS:
        native = json.loads((folder / f"{label}-samples.json").read_text())
        result[label] = {"timing": raw[label]}
        for kind in ("export", "preview"):
            pdf = folder / f"{label}-{kind}.pdf"
            result[label][kind] = {
                "pages": structure(pdf, preview=kind == "preview", baseline=binary.name == "baseline"),
                "bytes": pdf.stat().st_size,
                "appKitCG": native[kind],
                "poppler": poppler_samples(pdf),
            }
            for data in (native[kind], result[label][kind]["poppler"]["rgb"]):
                check_colors(data, label, (binary.name, kind))
        if binary.name != "baseline":
            # The same rendering engine should produce the same conversion from the source
            # for a vector PDF export and for a replay of the actual preview at 400%.
            for kind, accessor in [("Quartz", lambda e: e["appKitCG"]), ("Poppler", lambda e: e["poppler"]["rgb"])]:
                one, two = (accessor(result[label][name]) for name in ("export", "preview"))
                assert max(abs(a - b) for x, y in zip(one, two) for a, b in zip(x, y)) <= 2, (label, kind)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--pairs", type=int, default=0)
    parser.add_argument("--output", type=Path, default=REPO / "artifacts" / "macos-print-vector")
    args = parser.parse_args()
    if args.pairs < 0 or (args.pairs and not args.baseline):
        parser.error("paired measurements require --baseline")
    args.output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(dir=args.output.resolve(), prefix="vector-"))
    print(f"Evidence: {folder}", flush=True)
    candidate = compile_probe(folder)
    baseline = compile_probe(folder, args.baseline) if args.baseline else None
    binaries = [baseline, candidate] if baseline else [candidate]
    run(candidate, folder / "fixture-dir", "--fixture")
    source = folder / "fixture.pdf"
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    evidence = {
        "baselineRevision": args.baseline,
        "OS": platform.platform(),
        "fixtureSHA256": digest,
        "functional": {p.name: exercise(p, folder / f"verify-{p.name}") for p in binaries},
        "pairs": [],
        "conditions": {
            "visibility": "No application windows or controls in this drawing-only measurement; no physical print jobs",
            "timing": "Monotonic durations and net live allocator bytes on return",
            "previewGeneration": "First source loading and preparation for a 480×288pt print face",
            "previewReplayPDF": "Replay the actual preview drawing into a 1920×1152pt Quartz PDF context",
            "exportThreeFaces": "Export plain face, rotated face with one source image, and rotated cropped poster face",
        },
    }
    for index in range(args.pairs):
        order = binaries if index % 2 == 0 else binaries[::-1]
        pair = {"order": [p.name for p in order]}
        for p in order:
            pair[p.name] = json.loads(run(p, folder / f"timing-{index}-{p.name}"))
        evidence["pairs"].append(pair)
    if args.pairs:
        evidence["medianPairedDifference"] = {
            color: {
                key: {
                    field: median(pair["candidate"][color][key][field] - pair["baseline"][color][key][field]
                                  for pair in evidence["pairs"])
                    for field in ("milliseconds", "liveBytes")
                }
                for key in ("previewGeneration", "previewReplayPDF", "exportThreeFaces")
            }
            for color in COLORS
        }
    assert hashlib.sha256(source.read_bytes()).hexdigest() == digest, "Source PDF changed"
    (folder / "result.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
    print("PASS: PDF text, curves, source image, paper boxes, actual inks and all three paint modes")


if __name__ == "__main__":
    main()
