"""Replay continuation progress while a real confirmation request is held locally."""
from pathlib import Path
import json
import argparse
from run import check, build_probe, bundled_bridge, repository


def verify(width, sample):
    """Compare AppKit frames to the WPF continuation on KUMA."""
    retry = {299: (214.10, 79.5, 102.93, 62.90),
             300: (214.10, 79.5, 102.93, 62.90),
             420: (333.95, 53, 202.17, 36.40),
             876: (493.12, 26.5, 536.12, 9.90)}
    first = (205.65, 53, 63, 36.40) if width == 299 else (225.65, 26.5, 268.65, 9.90)
    expected = [first, retry[width], (91.67, 26.5, 134.67, 9.41)]
    assert sample["activeLights"] == 1 and sample["outerDelta"] == 0
    assert len(sample["phases"]) == len(expected)
    top = sample["phases"][0]["row"][1]
    for phase, (w, h, x, y) in zip(sample["phases"], expected):
        assert phase["focus"] and abs(phase["offset"]) < 0.1
        for key, box in [("row", [56, top, width - 74, h]),
                         ("stamp", [56, top, w, h]),
                         ("lamp", [x, top + y, 13, 13]),
                         ("rule", [56, top + h + 16, width - 74, 1])]:
            assert all(abs(a - b) < 0.1 for a, b in zip(phase[key], box)), (width, key, phase[key], box)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("output", type=Path)
    cli.add_argument("--probe", type=Path)
    cli.add_argument("--baseline", type=Path)
    cli.add_argument("--bridge", type=Path, default=bundled_bridge)
    args = cli.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    current = args.probe or build_probe(out/"current", repository/"src/TeXeed.Mac/Sources/TeXeedMac")
    apps = [("current", current)]
    if args.baseline:
        apps.append(("baseline", args.baseline))
    for width, flag in [(420, "--compression-narrow"), (300, "--wrapped"), (876, None), (299, "--lamp-wrap")]:
        pairs = []
        for index in range(8 if width == 420 and args.baseline else 1):
            pair = {}
            for name, app in apps[::(-1 if index%2 else 1)]:
                flags = ["--compression"] + ([flag] if flag else [])
                pair[name] = check(args.bridge.resolve(), out/f"{width}-{index}-{name}", app.resolve(),
                                   measure=True, retry_flags=flags)
            verify(width, pair["current"])
            pairs.append(pair)
            (out/f"{width}.json").write_text(json.dumps(pairs, indent=2)+"\n")

if __name__ == "__main__":
    main()
