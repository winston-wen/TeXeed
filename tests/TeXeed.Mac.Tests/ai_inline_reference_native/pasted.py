"""Use run.py's optimized probe and its matching historical binary."""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import zlib
import tempfile

from run import png, seed


def fixture(folder, grouped):
    project, home = folder / "project", folder / "home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    del entries[2:]
    pictures = [{"ImageBase64": base64.b64encode(png(*size)).decode()} for size in [(84, 52), (800, 80)]]
    for i, images in enumerate([pictures] if grouped else [[p] for p in pictures]):
        entries.append(dict(Id=f"pasted-{i}", Title="粘贴的图片", EntryKind="attachment",
                            Number=3+i, Images=images, AttachmentSelection=True))
    file.write_text(json.dumps(book))
    return project, home, file


def sample(binary, bridge, grouped=False, narrow=False, legacy=False, check_title=True):
    folder = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home, _ = fixture(folder, grouped)
    args = [binary, project, "--pasted"]
    if grouped:
        args.append("--grouped")
    if narrow:
        args.append("--narrow")
    if legacy:
        args.append("--legacy")
    process = subprocess.run(args, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             text=True, capture_output=True, timeout=25)
    (folder / "probe.log").write_text(process.stderr)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{folder}\n{process.stderr}")
    if not legacy and check_title:
        for dark, expected in (("true",(255,241,243)), ("false",(31,35,40))):
            pdf = (project / f"title-{dark}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image\b",pdf)
            fills = []
            for raw in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",pdf,re.S):
                try:
                    data = zlib.decompress(raw)
                except zlib.error:
                    continue
                fills.extend(tuple(round(float(x)*255) for x in rgb)
                             for rgb in re.findall(rb"([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+sc\b[^/]*?\bBT\b",data))
            assert expected in fills, (project, dark, fills)
    return json.loads(process.stdout)


def repeated_remove(bridge, folder):
    project, home, file = fixture(folder, True)
    book = json.loads(file.read_text())
    entry = book["Conversations"][0]["Entries"][-1]
    entry["Images"] *= 2
    entry["Files"] = [dict(Name="file.txt", MimeType="text/plain", Base64="YQ==")]
    file.write_text(json.dumps(book))

    def request(command, **fields):
        result = subprocess.run([bridge], env=dict(os.environ, TEXEED_HOME=str(home)),
                                input=json.dumps(dict(command=command, root=str(project),
                                                      conversationId="scenario", **fields)),
                                text=True, capture_output=True, check=True, timeout=10)
        return json.loads(result.stdout)["result"]["conversations"][0]["attachments"][0]

    item = request("aiNotebook")
    assert len(set(item["pastedImageIds"])) == 4
    key = item["pastedImageIds"][0]
    for _ in range(2):
        item = request("aiAttachmentRemove", attachmentId="pasted-0", attachmentItemId=key)
        assert item["pastedImageCount"] == 3 and len(item["rows"]) == 1
    for _ in range(3):
        item = request("aiAttachmentRemove", attachmentId="pasted-0", attachmentItemId=item["pastedImageIds"][0])
    assert item["pastedImageCount"] == 0 and len(item["rows"]) == 1


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Evidence directory printed by run.py")
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--baseline-bridge", type=Path)
    parser.add_argument("--baseline-pictures",action="store_true",help="Baseline probe also waits for pasted images")
    args = parser.parse_args()
    folder, bridge = args.folder.resolve(), args.bridge.resolve()
    repeated_remove(bridge, Path(tempfile.mkdtemp(dir=folder)))
    cases = {}
    for grouped in [False, True]:
        for narrow in [False, True]:
            key = ("group" if grouped else "separate") + ("380" if narrow else "860")
            cases[key] = sample(folder/"probe", bridge, grouped, narrow)
            print(key, cases[key], flush=True)
    if args.baseline_bridge:
        cases["pairs"] = []
        for i in range(8):
            runs = {"before": (folder/"baseline", args.baseline_bridge.resolve()), "candidate": (folder/"probe", bridge)}
            pair = {v: sample(*runs[v], legacy=v == "before" and not args.baseline_pictures, check_title=v != "before") for v in (runs if i % 2 else reversed(runs))}
            if i:
                cases["pairs"].append(pair)
    (folder/"pasted.json").write_text(json.dumps(cases, indent=2) + "\n")
