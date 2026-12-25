#!/usr/bin/env python3
"""Check native AI formula vector output with LaTeX assets from the release bridge."""
import argparse
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import re
import shutil
import subprocess
import tempfile
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
PRODUCT = Path("src/TeXeed.Mac/Sources/TeXeedMac")
FILES = ("AIReadingMath.swift", "AIReadingDisplayFormula.swift", "AIReadingTypography.swift")
OPTIONAL_FILES = ("AIFormulaPlaceholder.swift", "AIReadingScrollbar.swift", "AIReadingPointer.swift",
                  "AIReadingEmoji.swift")
SPECS = [
    {"source": r"\frac{x_i}{y^2}+\int_0^1 f(t)\,dt=x_3", "display": False},
    {"source": "u=" + "+".join(f"A_{{{i}}}" for i in range(1, 31)), "display": True},
]


def statistic(pdf):
    stem = pdf.with_suffix("")
    # Portable PPM lets the test check an independent PDF renderer without a Python image package.
    subprocess.run(["pdftoppm", "-r", "72", "-singlefile", pdf, stem], check=True, timeout=20)
    with stem.with_suffix(".ppm").open("rb") as img:
        def token():
            result = b""
            while char := img.read(1):
                if char == b"#" and not result:
                    img.readline()
                elif char.isspace():
                    if result:
                        return result
                else:
                    result += char
            raise RuntimeError("Truncated PPM: " + str(pdf))

        assert token() == b"P6", pdf
        size = [int(token()), int(token())]
        assert token() == b"255", pdf
        pixels = img.read()
    assert len(pixels) == 3 * size[0] * size[1], pdf
    colors = Counter(zip(pixels[0::3], pixels[1::3], pixels[2::3]))
    target = (219, 240, 250) if "alternate" in pdf.stem else (79, 28, 138)
    ink = sum(count for color, count in colors.items()
              if all(abs(value - wanted) <= 2 for value, wanted in zip(color, target)))
    total = size[0] * size[1]
    commands = []
    data = pdf.read_bytes()
    for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", data, re.S):
        try:
            commands.append(zlib.decompress(stream))
        except zlib.error:
            continue
    result = {
        "pixels": size,
        "imageObjects": len(re.findall(rb"/Subtype\s*/Image\b", data)),
        "inlineImages": sum(len(re.findall(rb"(?:^|\s)BI\s+", stream)) for stream in commands),
        "pathOperations": sum(len(re.findall(rb" [mclfh](?: |\n)", stream)) for stream in commands),
        "flatInkFraction": ink / total, "paperFraction": colors[255, 255, 255] / total,
    }
    assert result["imageObjects"] == result["inlineImages"] == 0 and result["pathOperations"] > 100, (pdf, result)
    return result, pixels


def verify(directory, previous):
    result = {}
    images = {}
    for pdf in directory.glob("*.pdf"):
        result[pdf.stem], images[pdf.stem] = statistic(pdf)
    for name in ("inline-zoom4", "inline-zoom8", "display-zoom4", "display-scrolled", "inline-alternate-theme"):
        sample = result[name]
        if previous:
            assert sample["flatInkFraction"] > 0.8, (name, sample)
        else:
            assert 0.008 < sample["flatInkFraction"] < 0.3 and sample["paperFraction"] > 0.75, (name, sample)
    for name in ("inline-textkit", "equation-image-view"):
        ink = result[name]["flatInkFraction"]
        assert (ink > 0.15 if previous else 0.001 < ink < 0.08), (name, result[name])
    assert images["inline-zoom4"] == images["inline-theme-restored"], "Returning to the same palette changed ink"
    geometry = json.loads((directory / "geometry.json").read_text())
    assert geometry["sameForeground"] and geometry["inlineBreakUnits"] > 1, geometry
    if not previous:
        assert geometry["cacheMode"] == 3, geometry
    return {"geometry": geometry, "renders": result}


def build(sources, target, cache):
    legacy = ["-D", "LEGACY_FORMULA_LINK"] if "let linkWidth:" in (sources / "AIReadingMath.swift").read_text() else []
    subprocess.run(["swiftc", *legacy, "-module-cache-path", cache, "-swift-version", "5", "-parse-as-library",
                    HERE / "FixtureTransport.swift", *(sources / name for name in FILES),
                    *(sources / name for name in OPTIONAL_FILES if (sources / name).is_file()), HERE / "Probe.swift",
                    "-o", target], check=True, timeout=90)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path,
                        default=REPO / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge")
    parser.add_argument("--sources", type=Path, default=REPO / PRODUCT)
    parser.add_argument("--baseline-ref", help="optionally build the old drawing from this Git commit, e.g. e753bfbf")
    parser.add_argument("--tex-bin", type=Path, help="add this TeX Live bin directory to PATH")
    parser.add_argument("--output", type=Path, default=REPO / "artifacts/ai-formula-vector-native")
    parser.add_argument("--pairs", type=int, default=0, help="alternate this many warm native measurement pairs")
    parser.add_argument("--retention-pairs", type=int, default=0, help="alternate this many 60-frame idle heap pairs")
    args = parser.parse_args()
    if not args.bridge.is_file() or shutil.which("pdftoppm") is None:
        parser.error("A built Mac bridge and Poppler pdftoppm are required.")
    if (args.pairs or args.retention_pairs) and not args.baseline_ref:
        parser.error("Comparisons require --baseline-ref.")
    args.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="formula-", dir=args.output.resolve()))
    print("Evidence:", output, flush=True)
    core, home = output / "Core", output / "Home"
    core.mkdir()
    home.mkdir()
    env = dict(os.environ, TEXEED_HOME=str(core), CFFIXED_USER_HOME=str(home))
    if args.tex_bin:
        env["PATH"] = str(args.tex_bin) + os.pathsep + env.get("PATH", "")
    bridge = subprocess.run([args.bridge.resolve()], env=env, check=True, timeout=100, capture_output=True,
                            input=json.dumps({"command": "aiMathAssets", "mathSpecs": SPECS}).encode())
    payload = json.loads(bridge.stdout)
    assert payload["ok"] and len(payload["result"]) == len(SPECS), payload
    assert all(item["asset"] and not item["error"] for item in payload["result"]), "TeX Live failed to produce SVG outlines."
    (output / "assets.json").write_bytes(bridge.stdout)
    versions = {"candidate": args.sources.resolve()}
    if args.baseline_ref:
        baseline = output / "baseline-source"
        baseline.mkdir()
        for name in FILES + OPTIONAL_FILES:
            path = f"{args.baseline_ref}:{PRODUCT / name}"
            result = subprocess.run(["git", "show", mac_history.source(path)], cwd=REPO, capture_output=True, check=name in FILES)
            if result.returncode == 0:
                (baseline / name).write_bytes(result.stdout)
        versions["baseline"] = baseline
    outcomes = {}
    for arm, sources in versions.items():
        binary = output / (arm + "-probe")
        build(sources, binary, output / "ModuleCache")
        subprocess.run([binary, output, arm], check=True, timeout=20)
        outcomes[arm] = verify(output / arm, arm == "baseline")
    if args.baseline_ref:
        for key in ("display", "inline", "inlineBreakUnits", "scroll", "backingScale"):
            assert outcomes["candidate"]["geometry"][key] == outcomes["baseline"]["geometry"][key], key
    outcomes["svgResponseSHA256"] = sha256(bridge.stdout).hexdigest()
    (output / "vector-proof.json").write_text(json.dumps(outcomes, indent=2) + "\n")
    for tag, count, flags in (
            ("warm", args.pairs, ("--measure", "--full-warmup")),
            ("initial-and-idle", args.retention_pairs, ("--retention",))):
        with (output / (tag + "-samples.jsonl")).open("w") as log:
            for index in range(count):
                order = ["baseline", "candidate"] if index % 2 == 0 else ["candidate", "baseline"]
                pair = {"pair": index + 1, "order": order}
                for arm in order:
                    result = subprocess.check_output([output / (arm + "-probe"), output, "measure-" + arm, *flags],
                                                     timeout=20)
                    pair[arm] = json.loads(result)
                print(json.dumps(pair, separators=(",", ":")), file=log)
    print("PASS native formula path output, ink rendering, and unchanged layout.")


if __name__ == "__main__":
    main()
