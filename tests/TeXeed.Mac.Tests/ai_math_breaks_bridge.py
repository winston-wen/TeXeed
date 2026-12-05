"""Check shared WPF TeX break metrics and ink-safe macOS formula slices."""

import argparse
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree

REPOSITORY = Path(__file__).resolve().parents[2]
FIXTURES = REPOSITORY / "tests/TeXeed.AppTests/Fixtures/inline-wrap"
BUNDLE = REPOSITORY / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge"
WPF_FORMULAS = {
    "ring": r"R_p=\mathbb{Z}_p[X]/(X^N+1)",
    "sum": "z=A_1+A_2+A_3+A_4+A_5+A_6+A_7+A_8+A_9",
    "short": "x_i",
    "fraction": r"\frac{a+b}{c-d}",
    "group": r"\left(\frac{x_1+x_2+x_3}{y_1-y_2-y_3}\right)^{m+n}",
}
CJK = r"\Pr(\text{所有位相互独立})=p_{独立}"
SIGNS = "x_1=y_2 + -z_3 + d_4 + e_5 + f_6 + g_7"
KERN = r"a_1=b_2+3\kern-1pt+4+c_5+d_6"
ITALIC = r"\mathit{ff}=j_1+f_2+T_3+W_4+V_5+f_6 + A_7 + J_8"
CURVE = "a+b+c+d+e+f"
INK_FIXTURE = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="-5 0 105 20"
 data-texeed-width="100" data-texeed-height="15" data-texeed-depth="5" data-texeed-breaks="25 55 76">
 <defs><path id="overhang" d="M0 0C40 0 40 10 0 10Z"/></defs>
 <g>
   <use href="#overhang" transform="translate(5 0)"/>
   <rect x="40" y="0" width="20" height="5"/>
   <rect x="58" y="0" width="8" height="5"/>
   <rect x="79" y="0" width="13" height="5"/>
 </g>
</svg>"""


def bridge_command(binary):
    if binary.suffix == ".dll":
        return [os.environ.get("DOTNET", "dotnet"), str(binary)]
    return [str(binary)]


def render(bridge, home, formulas):
    request = {"command": "aiMathAssets", "mathSpecs": [{"source": tex, "display": False} for tex in formulas]}
    run = subprocess.run(
        bridge, input=json.dumps(request), text=True, capture_output=True, check=True, timeout=35,
        env=dict(os.environ, TEXEED_HOME=str(home)),
    )
    response = json.loads(run.stdout)
    assert response["ok"], response
    output = response["result"]
    assert len(output) == len(formulas)
    return output


def cache_path(cache, formula, cjk=False):
    version = "latex-svg-v1" + ("-cjk-v1" if cjk else "")
    return cache / (sha256((version + "\nFalse\n" + formula).encode()).hexdigest().upper() + ".svg")


def assert_slices(result, cuts):
    assert result["error"] is None and result["asset"] and result["baseline"] > 0, result["error"]
    actual = result["slices"]
    if not cuts:
        assert not actual, result["source"]
        return
    edges = [0, *cuts, result["width"]]
    assert len(actual) == len(edges) - 1, (result["source"], actual)
    for index, piece in enumerate(actual):
        assert math.isclose(piece["left"], edges[index], abs_tol=1e-5), piece
        assert piece["width"] > 0 and math.isclose(piece["width"], edges[index + 1] - edges[index], abs_tol=1e-5), piece


def check_native_pixels(home, results):
    source = Path(__file__).with_name("AIInlineMathPixels.swift")
    executable = home / "pixel-check"
    subprocess.run(["swiftc", "-parse-as-library", str(source), "-o", str(executable)], check=True, timeout=35)
    subprocess.run([str(executable)], input=json.dumps(results), text=True, check=True, timeout=25)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=BUNDLE)
    parser.add_argument("--real-tex", action="store_true", help="also generate the WPF fixtures using a fresh TeX Live cache")
    parser.add_argument("--native-pixels", action="store_true", help="compare sliced AppKit SVG pixels with the whole SVG")
    args = parser.parse_args()
    bridge = bridge_command(args.bridge.resolve())
    with tempfile.TemporaryDirectory(prefix="texeed-inline-math-") as directory:
        home = Path(directory)
        cache = home / "ai/math-svg"
        cache.mkdir(parents=True)
        expected = []
        for name, source in WPF_FORMULAS.items():
            fixture = FIXTURES / (name + ".svg")
            shutil.copyfile(fixture, cache_path(cache, source))
            svg = ElementTree.parse(fixture).getroot()
            expected.append([float(value) for value in svg.get("data-texeed-breaks", "").split()])
        cache_path(cache, CURVE).write_text(INK_FIXTURE)
        shutil.copyfile(FIXTURES.parent / "formula-cjk/inline.svg", cache_path(cache, CJK, cjk=True))
        cached = render(bridge, home, [*WPF_FORMULAS.values(), CURVE, CJK])
        for result, cuts in zip(cached, [*expected, [40, 81], [98.6932091813901]], strict=True):
            assert_slices(result, cuts)

        fresh = []
        if args.real_tex:
            # Check the real local renderer separately from reuse of WPF cache entries.
            fresh = render(bridge, home / "cold", [*WPF_FORMULAS.values(), CJK, SIGNS, KERN, ITALIC])
            for result, cuts in zip(fresh[:len(expected)], expected, strict=True):
                assert_slices(result, cuts)
            chinese, signs, kern, italic = fresh[len(expected):]
            cjk_svg = ElementTree.fromstring(chinese["asset"])
            assert cjk_svg.get("data-texeed-cjk-font") in (
                "Source Han Serif SC", "Noto Serif CJK SC", "SimSun", "FandolSong-Regular.otf"
            ), cjk_svg.attrib
            assert len(chinese["slices"]) == 2, chinese["slices"]
            assert len(signs["slices"]) == 7, signs["slices"]  # No cut after the unary minus.
            assert_slices(kern, [])  # The original TeX survives when marking the numeric dimension fails.
            assert kern["width"] > 60
            assert len(italic["slices"]) >= 8, italic["slices"]
        if args.native_pixels:
            check_native_pixels(home, cached + fresh)
    print("PASS: WPF inline formula metrics, CJK outlines, atomic groups, true curve extrema, and overlapping glyph boundaries")


if __name__ == "__main__":
    main()
