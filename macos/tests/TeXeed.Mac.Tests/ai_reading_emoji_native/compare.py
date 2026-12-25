"""Pair reading layout against a source revision with the same font resources."""

import argparse
import json
from pathlib import Path
import sys
import plistlib
from statistics import median
import subprocess

from run import HERE, ROOT, SOURCE, files_at

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history


def compile_variant(output, name, sources):
    contents = output / f"{name}.app" / "Contents"
    binary = contents / "MacOS" / "Measure"
    binary.parent.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": f"org.texeed.ReadingEmojiBenchmark.{name}",
        "CFBundleExecutable": "Measure", "CFBundlePackageType": "APPL"
    }))
    files_at(contents / "Resources/Assets")
    subprocess.run(["xcrun","swiftc","-O","-parse-as-library",*sources,HERE/"Performance.swift","-o",binary], check=True)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pairs", type=int, default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    historical = args.output / "previous-typography.swift"
    path = (SOURCE / "AIReadingTypography.swift").relative_to(ROOT)
    historical.write_bytes(subprocess.check_output(["git", "show", mac_history.source(f"{args.baseline}:{path}")],cwd=ROOT))
    variants = {
        "before":compile_variant(args.output,"Before",[historical]),
        "after":compile_variant(args.output,"After",[SOURCE/"AIReadingTypography.swift",SOURCE/"AIReadingEmoji.swift"])
    }
    pairs = []
    for index in range(args.pairs + 1):
        sample = {}
        for key in (("before","after") if index % 2 else ("after","before")):
            sample[key] = json.loads(subprocess.check_output([variants[key]],text=True,timeout=30))
        if index:
            pairs.append(sample)
    changes = {phase:{metric:round(median(pair["after"][phase][metric]-pair["before"][phase][metric]
                                           for pair in pairs),3)
                      for metric in pairs[0]["before"][phase]}
               for phase in pairs[0]["before"]}
    evidence = {"baseline":args.baseline,"pairCount":args.pairs,"warmupPairs":1,"paragraphs":160,"width":510,
                "settleMs":35,"macOS":subprocess.check_output(["sw_vers","-productVersion"],text=True).strip(),
                "pairedMedians":changes,"samples":pairs}
    (args.output/"native-paired.json").write_text(json.dumps(evidence,indent=2)+"\n")
    print(json.dumps(changes))


if __name__ == "__main__":
    main()
