"""Compare the same native reader fixture on the previous and current Mac sources."""
import argparse
import json
from pathlib import Path
import platform
import subprocess
import tempfile

fixture = Path(__file__).resolve().with_name("Reader.swift")
repository = fixture.parents[3]
source_path = Path("src/TeXeed.Mac/Sources/TeXeedMac")


def build(source, binary):
    files = sorted(path for path in source.glob("*.swift") if path.name not in {"main.swift", "AppDelegate.swift"})
    subprocess.run(["swiftc", "-swift-version", "6", "-O", "-parse-as-library",
                    *map(str, files), str(fixture), "-o", str(binary)], check=True, cwd=repository)


def measure(previous):
    with tempfile.TemporaryDirectory(prefix="texeed-perf-") as temporary:
        directory = Path(temporary)
        archive = subprocess.check_output(["git", "archive", previous, str(source_path)], cwd=repository)
        subprocess.run(["tar", "-x", "-C", directory], input=archive, check=True)
        binaries = {"prior": directory / "prior", "current": directory / "current"}
        build(directory / source_path, binaries["prior"])
        build(repository / source_path, binaries["current"])
        result = {key: [] for key in binaries}
        for key in ("prior", "current", "current", "prior", "prior", "current"):
            result[key].append(json.loads(subprocess.check_output([str(binaries[key])], timeout=45)))
        return {"priorCommit": previous, "macOS": platform.mac_ver()[0], "architecture": platform.machine(),
                "swift": subprocess.check_output(["swiftc", "--version"], text=True).splitlines()[0],
                "batches": result}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prior", default="1cf4980")
    parser.add_argument("output", type=Path)
    arguments = parser.parse_args()
    arguments.output.write_text(json.dumps(measure(arguments.prior), indent=2) + "\n")
