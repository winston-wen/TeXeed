#!/usr/bin/env python3
"""Compare AppKit tab switching in paired off-screen workspaces."""

import argparse
import json
from pathlib import Path
import platform
from statistics import median
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pairs", default=7, type=int)
    args = parser.parse_args()
    binaries = ("previous", "candidate")
    rows = []
    for index in range(args.pairs + 1):
        row = {}
        for name in binaries if index % 2 else reversed(binaries):
            command = [getattr(args, name).resolve()]
            if name == "previous":
                command.append("--previous")
            result = subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE, timeout=15)
            row[name] = json.loads(result.stdout)
        rows.append(row)

    warmup, *pairs = rows
    summary = {action: {
        measurement: {name: median(row[name][action][measurement] for row in pairs) for name in binaries}
        for measurement in ("dispatchMs", "settledMs", "heapDelta", "controlsBefore", "controlsAfter")
    } for action in ("clickNeighbor", "swipeNeighbor", "verticalOverflow")}
    report = {"system": platform.mac_ver()[0], "baseline": "3fd98ffd",
              "warmup": warmup, "samples": pairs, "summary": summary}
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
