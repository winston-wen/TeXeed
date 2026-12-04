"""Compare the same native Markdown fixture on two macOS source revisions."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import statistics
import subprocess
import tempfile
import textwrap

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
SOURCE = Path("src/TeXeed.Mac/Sources/TeXeedMac")
BRIDGE = Path("src/TeXeed.Mac.Bridge/TeXeed.Mac.Bridge.csproj")
SAMPLE = "阅读笔记.MARKDOWN"
IMAGE = ("iVBORw0KGgoAAAANSUhEUgAAALQAAAA8CAIAAABATAfQAAAA20lEQVR4nO3SMQ0CARAAwVeHMBRRIAEdaKCkAwNsQkFylzDJCNhij8fzBR8d"
         "4wWsZQ6SOUjmIJmDZA6SOUjmIJmDZA6SOUjmIJmDZA6SOUjmIJmDZA6SOUjmIJmDZA6SOUhfzXE6X/mJy+2+hDnWGX/CHHuNP2GOvcafMMde"
         "40+YY6/xJ8yx1/gT5thr/Alz7DX+hDn2Gn/CHHuNP2GOvcaf+P0c/CdzkMxBMgfJHCRzkMxBMgfJHCRzkMxBMgfJHCRzkMxBMgfJHCRzkMxB"
         "MgfJHCRzkMxBMgfpDYyw5vBnzCQsAAAAAElFTkSuQmCC")


def load_fixture():
    windows_test = (REPO / "tests/TeXeed.AppTests/MarkdownDocumentTests.cs").read_text()
    names = ("MarkdownDocumentSample", "MarkdownAdditionalTable")
    blocks = [textwrap.dedent(re.search(rf'{name} = """\n(.*?)\n        """;', windows_test, re.S).group(1))
              for name in names]
    return ("\n\n".join(blocks) + "\n").replace("\n", "\r\n").encode("utf-8-sig")


def build(source, directory, dotnet, candidate):
    swift = directory / "Swift"
    shutil.copytree(source / SOURCE, swift)
    main = swift / "AppDelegate.swift"
    main.write_text(main.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain"))
    app = directory / "Probe.app"
    binary = app / "Contents/MacOS/Probe"
    binary.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "org.texeed.MarkdownPerformance",
        "CFBundleExecutable": "Probe", "CFBundlePackageType": "APPL"
    }))
    shutil.copytree(REPO / "prototypes/ai-chat-v02/vendor/katex", app / "Contents/Resources/katex")
    flags = ["-DCANDIDATE"] if candidate else []
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", *flags, *sorted(swift.glob("*.swift")),
                    HERE / "PerfProbe.swift", "-o", binary], check=True)
    output = directory / "Bridge"
    subprocess.run([dotnet, "publish", source / BRIDGE, "-c", "Release", "-r", "osx-arm64",
                    "--self-contained", "-o", output], check=True)
    return binary, output / "TeXeed.Mac.Bridge"


def bridge_profile(root, dotnet, baseline, candidate):
    folder = root / "ManagedProfile"
    folder.mkdir()
    (folder / "ManagedProfile.csproj").write_text(
        '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType>'
        '<TargetFramework>net10.0</TargetFramework><ImplicitUsings>enable</ImplicitUsings>'
        '<Nullable>enable</Nullable></PropertyGroup></Project>')
    shutil.copy2(HERE / "BridgeProfile.cs", folder / "Program.cs")
    fixture = folder / SAMPLE
    fixture.write_bytes(load_fixture())
    subprocess.run([dotnet, "build", "-c", "Release"], cwd=folder, check=True)
    return json.loads(subprocess.check_output([dotnet, folder / "bin/Release/net10.0/ManagedProfile.dll",
                                              baseline, candidate, fixture]))


def measure(baseline, dotnet, rounds):
    fixture = load_fixture()
    image = base64.b64decode(IMAGE)
    with tempfile.TemporaryDirectory(prefix="texeed-md-perf-") as temporary:
        root = Path(temporary)
        source = root / "Historical"
        source.mkdir()
        archive = subprocess.check_output(["git", "archive", baseline, "src", "Directory.Build.props"], cwd=REPO)
        subprocess.run(["tar", "-x", "-C", source], input=archive, check=True)
        base_app, base_bridge = build(source, root / "BaseBuild", dotnet, candidate=False)
        current_app, current_bridge = build(REPO, root / "CandidateBuild", dotnet, candidate=True)
        runs = [("baseline", base_app, base_bridge, "source"),
                ("candidate", current_app, current_bridge, "source"),
                ("candidate", current_app, current_bridge, "preview")]
        rows = []
        for index in range(rounds + 2):
            for label, app, bridge, mode in runs if index % 2 == 0 else reversed(runs):
                sample = root / f"{index}-{label}-{mode}"
                sample.mkdir()
                (sample / SAMPLE).write_bytes(fixture)
                (sample / "sample.png").write_bytes(image)
                env = {**os.environ, "TEXEED_MAC_BRIDGE": str(bridge), "TEXEED_HOME": str(sample / "State")}
                result = subprocess.run([app, sample / SAMPLE, mode], env=env, timeout=18, check=True, stdout=subprocess.PIPE)
                rows.append({"version": label, "round": index + 1, "warmup": index < 2, **json.loads(result.stdout)})
        medians = {}
        for label, _, _, mode in runs:
            measured = [row for row in rows if row["version"] == label and row["mode"] == mode and not row["warmup"]]
            medians[f"{label}-{mode}"] = {key: round(statistics.median(values), 2)
                                           for key in ("previewOpenMs", "activationMs", "keyboardEditMs", "saveMs",
                                                       "visibleTargets", "nativeEditorsIdle", "nativeEditorsFocused")
                                           if (values := [row[key] for row in measured if row[key] is not None])}
        def fingerprint(path):
            return hashlib.sha256(path.read_bytes()).hexdigest()
        base_dll = base_bridge.with_name(base_bridge.name + ".dll")
        current_dll = current_bridge.with_name(current_bridge.name + ".dll")
        return {"baselineCommit": baseline, "fixtureSHA256": hashlib.sha256(fixture).hexdigest(),
                "imageSHA256": hashlib.sha256(image).hexdigest(), "swift": subprocess.check_output(
                    ["xcrun", "swiftc", "--version"], text=True).splitlines()[0],
                "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
                "dotnet": subprocess.check_output([dotnet, "--version"], text=True).strip(),
                "baselineProbeSHA256": fingerprint(base_app), "candidateProbeSHA256": fingerprint(current_app),
                "baselineBridgeSHA256": fingerprint(base_dll), "candidateBridgeSHA256": fingerprint(current_dll),
                "medians": medians, "samples": rows, "managedRenderSamples": bridge_profile(root, dotnet, base_dll, current_dll)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--baseline", default="1cf4980")
    parser.add_argument("--dotnet", default=os.environ.get("DOTNET", "dotnet"))
    parser.add_argument("--rounds", type=int, default=7)
    args = parser.parse_args()
    if args.rounds <= 0:
        parser.error("--rounds must be positive")
    args.output.write_text(json.dumps(measure(args.baseline, args.dotnet, args.rounds), indent=2) + "\n")
