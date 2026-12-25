"""Exercise Mac AI Settings and its actual OAuth bridge without opening a real browser."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[2]


def compile_probe(workspace, sources):
    swift = workspace / "source"
    swift.mkdir(parents=True)
    for file in sources.glob("*.swift"):
        shutil.copy2(file, swift / file.name)
    delegate = swift / "AppDelegate.swift"
    code = delegate.read_text()
    settings_constructor = re.search(r"AISettingsView\((modelDirectory: \w+)?\)", code)
    if not settings_constructor:
        raise ValueError("Update the offscreen settings constructor for this AppDelegate version")
    settings_arguments = settings_constructor.group(1) or ""
    settings_probe_arguments = ", ".join(arg for arg in (settings_arguments, "openAuthorization: OAuthUIProbe.openMockBrowser") if arg)
    replacements = {
        "@main struct TeXeedMain": "struct TeXeedMain",
        f"AISettingsView({settings_arguments})": f"AISettingsView({settings_probe_arguments})",
        "window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)": "window.orderFront(nil)",
        "        window.center()\n": "",
    }
    for original, probe in replacements.items():
        if original not in code:
            raise ValueError("Update the offscreen synthetic OAuth harness for this AppDelegate version")
        code = code.replace(original, probe, 1)
    delegate.write_text(code)
    settings = swift / "AISettingsView.swift"
    revoke = "AIOAuth.revoke(account, for: profile)"
    settings.write_text(settings.read_text().replace(revoke, "OAuthUIProbe.mockRevoke(account, for: profile)"))
    binary = workspace / "probe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sorted(swift.glob("*.swift")),
                    SOURCE / "NativeOAuth.swift", "-o", binary], check=True)
    return binary


def run_probe(workspace, binary, bridge, measure=None, verify_activation=False):
    home = workspace / "home"
    home.mkdir(parents=True)
    env = dict(os.environ, CFFIXED_USER_HOME=str(home), TEXEED_HOME=str(workspace / "ai-home"),
               TEXEED_MAC_BRIDGE=str(bridge))
    arguments = [binary, "--probe"] + ([f"--measure-{measure}"] if measure else [])
    if verify_activation:
        arguments.append("--probe-activation")
    result = subprocess.run(arguments, env=env, timeout=70, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(result.stdout, end="", flush=True)
    if result.returncode != 0 or "PASS completed native OAuth probe" not in result.stdout:
        raise SystemExit(result.returncode or 1)
    if measure:
        return json.loads(next(line for line in result.stdout.splitlines() if line.startswith("{")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path,
                        default=ROOT / "artifacts/macos/TeXeed.app/Contents/Resources/Runtime/TeXeed.Mac.Bridge")
    parser.add_argument("--sources", type=Path, default=ROOT / "src/TeXeed.Mac/Sources/TeXeedMac")
    parser.add_argument("--baseline-sources", type=Path)
    parser.add_argument("--measure-output", type=Path)
    parser.add_argument("--measure", choices=("rename", "logout", "activate-signed-out", "activate-authorized"), default="rename")
    args = parser.parse_args()
    if args.measure_output and not args.baseline_sources:
        parser.error("--measure-output requires --baseline-sources")
    bridge = args.bridge.resolve()
    with tempfile.TemporaryDirectory(prefix="texeed-native-oauth-") as temporary:
        workspace = Path(temporary)
        current = compile_probe(workspace / "current", args.sources)
        run_probe(workspace / "verify", current, bridge, verify_activation=args.measure.startswith("activate-"))
        if args.measure_output:
            baseline = compile_probe(workspace / "baseline", args.baseline_sources)
            samples = []
            for i in range(6 if args.measure == "rename" else 8):
                variants = [("baseline", baseline), ("current", current)]
                pair = {name: run_probe(workspace / f"sample-{i}-{name}", binary, bridge, measure=args.measure)
                        for name, binary in variants[::(-1 if i % 2 else 1)]}
                if i:
                    samples.append(pair)
            args.measure_output.parent.mkdir(parents=True, exist_ok=True)
            args.measure_output.write_text(json.dumps(samples, indent=2) + "\n")


if __name__ == "__main__":
    main()
