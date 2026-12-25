"""Verify native short-edge manual duplex with disposable PDF staging."""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import shutil
import statistics
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
TRANSPORT_HARNESS = HERE.parent / "print_submit_shortcut_native" / "run.py"
SPEC = importlib.util.spec_from_file_location("print_test_transport", TRANSPORT_HARNESS)
TRANSPORT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(TRANSPORT)
METRICS = ("refeedMs", "dispatchMs", "finishedMs", "settledMs", "liveBytes", "visibleControls", "visibleParentControls")


def run(binary, fixture, output, action, baseline=False, measure=False, baseline_has_escape=False):
    output.mkdir()
    preferences = output / "preferences"
    preferences.mkdir()
    flags = (["--baseline"] if baseline else []) + (["--measure"] if measure else [])
    if baseline and not baseline_has_escape:
        flags.append("--broken-escape")
    env = dict(os.environ, CFFIXED_USER_HOME=str(preferences))
    result = subprocess.run([binary, fixture, output, action, *flags], env=env,
                            capture_output=True, text=True, timeout=20)
    (output / "native.log").write_text(result.stdout + result.stderr)
    if result.returncode or not result.stdout.strip():
        raise RuntimeError(f"{output.name}: {result.returncode}\n{result.stderr}")
    return json.loads(result.stdout)


def compare_color_footprints(before, candidate):
    if before.keys() != candidate.keys():
        raise RuntimeError("The set of printed fixture colors changed")
    for color, old in before.items():
        new = candidate[color]
        if any(abs(a - b) > 1 for a, b in zip(old[:4], new[:4])):
            raise RuntimeError(f"The {color} outline moved: {old[:4]} to {new[:4]}")
        perimeter = 2 * (old[2] - old[0] + old[3] - old[1] + 2) + 4
        if abs(old[4] - new[4]) > perimeter:
            raise RuntimeError(f"The {color} coverage changed: {old[4]} to {new[4]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=TRANSPORT.ROOT / "artifacts/macos-print-manual-duplex")
    parser.add_argument("--baseline", metavar="REVISION")
    parser.add_argument("--baseline-has-escape", action="store_true", help="Compare with a build that already cancels the refeed sheet on Escape")
    parser.add_argument("--reuse-probes", type=Path)
    parser.add_argument("--pairs", type=int, default=0)
    options = parser.parse_args()
    if options.pairs < 0 or (options.pairs and not options.baseline):
        parser.error("paired measurements require --baseline")
    fixture = options.fixture.resolve()
    if hashlib.sha256(fixture.read_bytes()).hexdigest() != TRANSPORT.SHARED_DIGEST:
        parser.error("expected the shared Windows three-page mixed-size fixture")
    options.output.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="manual-duplex-", dir=options.output.resolve()))
    print(f"Evidence: {output}", flush=True)
    source = output / "source.pdf"
    shutil.copyfile(fixture, source)
    binary_root = options.reuse_probes or output
    candidate = binary_root / "candidate"
    before = binary_root / "before"
    if not options.reuse_probes:
        TRANSPORT.compile_probe(candidate, probe_file=HERE / "Probe.swift", capture_export=True)
        if options.baseline:
            TRANSPORT.compile_probe(before, options.baseline, probe_file=HERE / "Probe.swift", capture_export=True)
    variants = [("candidate", candidate, False)]
    if options.baseline:
        variants.insert(0, ("before", before, True))
    if options.reuse_probes:
        prior = json.loads((binary_root / "native.json").read_text())
        if (prior["baseline"] != options.baseline or prior["fixtureSHA256"] != TRANSPORT.SHARED_DIGEST
                or prior["baselineHasEscape"] != options.baseline_has_escape):
            parser.error("reused probes must have been verified with the same baseline and fixture")
        functional = prior["functional"]
    else:
        functional = {
            action: {name: run(binary, source, output / f"{action}-{name}", action,
                               baseline=baseline, baseline_has_escape=options.baseline_has_escape)
                     for name, binary, baseline in variants}
            for action in ("confirm", "cancel", "escape", "override", "long-cancel")
        }
        if options.baseline:
            before, candidate = (functional["override"][name] for name in ("before", "candidate"))
            if before["colors"] != candidate["colors"]:
                raise RuntimeError("Local print page colors changed")
            if before["artworkBackend"] == candidate["artworkBackend"]:
                for field in ("previewSHA256", "exportPixelsSHA256"):
                    if before[field] != candidate[field]:
                        raise RuntimeError(f"Preview or export changed for {field}")
            else:
                # Rendered boundaries admit a one-pixel antialiasing difference when
                # comparing a source PDF to the same PDF downsampled through a bitmap.
                compare_color_footprints(before["previewFootprint"], candidate["previewFootprint"])
                if len(before["exportFootprints"]) != len(candidate["exportFootprints"]):
                    raise RuntimeError("Export changed face count")
                for a, b in zip(before["exportFootprints"], candidate["exportFootprints"]):
                    compare_color_footprints(a, b)
    samples, differences = {}, {}
    if options.pairs:
        for action in ("confirm", "cancel"):
            pairs = []
            for index in range(options.pairs + 1):
                order = variants[::(-1 if index % 2 else 1)]
                pair = {}
                for name, binary, baseline in order:
                    result = run(binary, source, output / f"{action}-{index}-{name}", action,
                                 baseline=baseline, measure=True, baseline_has_escape=options.baseline_has_escape)
                    pair[name] = {key: result[key] for key in METRICS}
                if index:
                    pairs.append(pair)
            samples[action] = pairs
            differences[action] = {
                key: statistics.median(pair["candidate"][key] - pair["before"][key] for pair in pairs)
                for key in METRICS
            }
    if hashlib.sha256(source.read_bytes()).hexdigest() != TRANSPORT.SHARED_DIGEST:
        raise RuntimeError("The source PDF was changed")
    report = {"fixtureSHA256": TRANSPORT.SHARED_DIGEST, "baseline": options.baseline,
              "baselineHasEscape": options.baseline_has_escape,
              "macOS": platform.mac_ver()[0], "architecture": platform.machine(), "physicalJobs": 0,
              "functional": functional, "samples": samples, "pairedMedianChange": differences}
    (output / "native.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print("PASS native refeed, rendered fronts and backs, button cancellation, and Escape", flush=True)
    print(json.dumps(differences, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
