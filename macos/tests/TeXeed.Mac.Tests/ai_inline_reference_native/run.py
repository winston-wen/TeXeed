#!/usr/bin/env python3
"""Exercise the populated AppKit lists, native input, and persistence via the local bridge."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
import re
from pathlib import Path
import sys
import struct
import subprocess
import tempfile
import zlib

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def png(width=36, height=16):
    def chunk(kind, contents):
        return struct.pack(">I", len(contents)) + kind + contents + struct.pack(">I", zlib.crc32(kind + contents))
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    bitmap = zlib.compress((b"\0" + b"\x33\x66\xcc" * width) * height)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", bitmap) + chunk(b"IEND", b"")


def seed(project, home, long_source=False):
    project.mkdir(parents=True)
    (project / "main.tex").write_text("合成源文")
    thumb = png()
    (project / "thumb.png").write_bytes(thumb)
    (project / "wide.png").write_bytes(png(800,80))
    (project / "comment.png").write_bytes(png(84,52))
    base = base64.b64encode(thumb).decode()
    raw = [
        {"Id":"ref-source","EntryKind":"reference","Title":"main.tex · 源码批注","Question":"源码批注","Number":1,
         "Sources":[{"File":"main.tex","StartLine":1,"EndLine":1,"Offset":0,"Text":"合成源文","Revision":"0"*64}]},
        {"Id":"ref-pdf","EntryKind":"reference","Title":"PDF 第 1 页","Question":"PDF 批注","Number":2,
         "PdfBlocks":[{"Page":page,"X":3,"Y":4,"Width":36,"Height":16,"ImageBase64":base if page!=3 else base64.b64encode(png(1600,1000)).decode()} for page in (3,2,2,1)]},
        {"Id":"att-file","EntryKind":"attachment","Title":"sample.txt","Number":3,
         "Files":[{"Name":"sample.txt","MimeType":"text/plain","Base64":"ZGF0YQ=="}]},
        {"Id":"att-folder","EntryKind":"attachment","Title":"参考资料","Number":4,
         "Files":[{"Name":"参考资料/one.txt","FolderPath":"参考资料/","MimeType":"text/plain","Base64":"ZGF0YQ=="}]},
        {"Id":"att-image","EntryKind":"attachment","Title":"thumb.png","Number":5,
         "Files":[{"Name":"thumb.png","MimeType":"image/png","Base64":base}]}
    ]
    if long_source:
        raw[0]["Sources"][0].update(EndLine=60,Text="\n".join(f"第{i}行" for i in range(1,61)))
    index = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)
    index.write_text(json.dumps({"ActiveConversationId":"scenario","Conversations":[
        {"Id":"scenario","Title":"复测夹具","Draft":"主草稿不动","Permission":2,"Entries":raw}
    ]}, ensure_ascii=False))


def compile_probe(sources, binary):
    subprocess.run(["swiftc","-swift-version","5","-O","-whole-module-optimization","-parse-as-library",
                    *sorted(p for p in sources.glob("*.swift") if p.name != "AppDelegate.swift"),
                    HERE/"Probe.swift","-o",binary], check=True, timeout=180)


def verify_check_marks(project):
    for state in ("focused", "off"):
        pdf = (project / f"check-{state}.pdf").read_bytes()
        assert not re.search(rb"/Subtype\s*/Image\b", pdf), state
        streams = []
        for raw in re.findall(rb"stream\r?\n(.*?)\r?\nendstream", pdf, re.S):
            try:
                streams.append(zlib.decompress(raw))
            except zlib.error:
                continue
        commands = b" ".join(b" ".join(data.split()) for data in streams if b" cm " in data)
        assert b"[ 1 2 ] 0 d" in commands and b"2 2 m 18 2 l 18 12 l 2 12 l h S" in commands
        assert (b"3 7 m 6 10 l 11 3 l S" in commands) == (state == "focused")
        if state == "focused":
            assert b"1.5 w" in commands


def sample(binary, folder, bridge, measure, long_source=False, foreground=False):
    folder.mkdir(exist_ok=True)
    project, home = folder/"project", folder/"home"
    seed(project, home, long_source)
    env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, project, *(["--measure-only"] if measure else []), *(["--long"] if long_source else []), *(["--foreground-preview"] if foreground else [])], env=env,
                            capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(result.stderr)
    (folder/"geometry.json").write_text(result.stdout)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(result.stderr)
    if not measure and not long_source and not foreground:
        verify_check_marks(project)
        for action in ("toggle","done"):
            pdf = (project/f"{action}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image\b", pdf)
            assert any(b"[ 1 2 ] 0 d" in b" ".join(zlib.decompress(raw).split())
                       for raw in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",pdf,re.S) if raw.startswith(b"x"))
        for name in ("editor", "remove"):
            pdf = (project / f"{name}.pdf").read_bytes()
            assert not re.search(rb"/Subtype\s*/Image\b", pdf), name
            streams=[]
            for stream in re.findall(rb"stream\r?\n(.*?)\r?\nendstream",pdf,re.S):
                try:
                    streams.append(zlib.decompress(stream))
                except zlib.error:
                    continue
            assert any(b"BT" in data and b"Tf" in data for data in streams), name
            assert not any(re.search(rb"(?:^|\s)BI\s", data) for data in streams), name
    return json.loads(result.stdout)


def verify_atomic_bridge(bridge, root):
    project, home = root/"project", root/"home"
    seed(project, home)
    env = dict(os.environ, TEXEED_HOME=str(home))
    def request(command, **values):
        result = subprocess.run([bridge],env=env,input=json.dumps({
            "command":command,"root":str(project),"conversationId":"scenario",**values
        }),text=True,capture_output=True,check=True,timeout=15)
        return json.loads(result.stdout)
    def source():
        return request("aiNotebook")["result"]["conversations"][0]["references"][0]
    image = {"imageBase64":base64.b64encode(png()).decode()}
    failed = request("aiAnnotationUpdate",referenceDrafts=[
        {"id":"ref-source","text":"不能提前写回","addedImages":[image]},
        {"id":"absent","text":"Missing row"}
    ])
    assert not failed["ok"] and source()["text"] == "源码批注" and source()["imageCount"] == 0, failed
    for text in ("先保存一张","再加一张"):
        assert request("aiAnnotationUpdate",referenceDrafts=[{"id":"ref-source","text":text,"addedImages":[image]}])["ok"]
    assert request("aiAnnotationUpdate",referenceDrafts=[{"id":"ref-source","text":"只改文字","addedImages":[]}])["ok"]
    assert source()["text"] == "只改文字" and source()["imageCount"] == 2
    failed = request("aiAnnotationUpdate",referenceDrafts=[{"id":"ref-source","text":"冲突",
        "imageEdits":[{"removeIndex":0,"expectedHash":"00"}]}])
    assert not failed["ok"] and source()["imageCount"] == 2 and source()["text"] == "只改文字"
    digest=sha256(image["imageBase64"].encode()).hexdigest().upper()
    assert request("aiAnnotationUpdate",referenceDrafts=[{"id":"ref-source","text":"连续编辑",
        "imageEdits":[{"add":image}]*12+[{"removeIndex":1,"expectedHash":digest}]}])["ok"]
    assert source()["imageCount"] == 13
    legacy_project, legacy_home = root/"legacy", root/"legacy-home"
    seed(legacy_project, legacy_home)
    index = next((legacy_home/"ai/projects").glob("*.json"))
    book = json.loads(index.read_text())
    book["Conversations"][0]["Entries"][0].update(EntryKind="attachment", Images=[{"ImageBase64":image["imageBase64"]}], AttachmentSelection=False)
    index.write_text(json.dumps(book))
    project = legacy_project
    env["TEXEED_HOME"] = str(legacy_home)
    added = {"imageBase64":base64.b64encode(png(84,52)).decode()}
    result = request("aiAnnotationUpdate",referenceDrafts=[{"id":"ref-source","text":"混合引用","imageEdits":[{"add":added}]}])
    assert result["ok"], result
    entries=json.loads(index.read_text())["Conversations"][0]["Entries"]
    assert entries[0]["EntryKind"] == "reference" and entries[0]["Images"][0]["ImageBase64"] == added["imageBase64"]
    assert entries[1]["EntryKind"] == "attachment" and entries[1]["Images"][0]["ImageBase64"] == image["imageBase64"]
    assert entries[1]["AttachmentSelection"] is False
    # A valid ancillary text chunk varies file size independently of image dimensions.
    def sized_picture(size):
        raw = png()
        chunk = b"tEXtNote\0" + b"X" * (size - len(raw) - 17)
        picture = raw[:-12] + struct.pack(">I", len(chunk) - 4) + chunk + struct.pack(">I", zlib.crc32(chunk)) + raw[-12:]
        assert len(picture) == size
        return {"imageBase64":base64.b64encode(picture).decode()}

    def append(size):
        return request("aiAnnotationUpdate",referenceDrafts=[{
            "id":"ref-pdf","text":"临界大小","imageEdits":[{"add":sized_picture(size)}]}])["ok"]

    assert not append(8 * 1024 * 1024 + 1)
    assert append(8 * 1024 * 1024)
    assert not append(4 * 1024 * 1024 + 1)
    assert append(4 * 1024 * 1024 - 1)
    print("PASS invalid multi-row batch is atomic; appending and text-only edits preserve saved images")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-inline-reference")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline")
    parser.add_argument("--foreground-preview",action="store_true",help="Activate a temporary project and check real modal key transfers")
    parser.add_argument("--pairs",type=int,default=7)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="populated-", dir=args.output.resolve()))
    print("Evidence:", work, flush=True)
    binary = args.binary.resolve() if args.binary else work / "probe"
    source = Path("src/TeXeed.Mac/Sources/TeXeedMac")
    with ThreadPoolExecutor(2) as pool:
        builds = []
        if not args.binary:
            builds.append(pool.submit(compile_probe, ROOT / source, binary))
        if args.baseline:
            older = work / "baseline-source"
            older.mkdir()
            archive = subprocess.check_output(mac_history.archive(args.baseline, str(source)),cwd=ROOT)
            subprocess.run(["tar","-xf","-","-C",older],input=archive,check=True)
            builds.append(pool.submit(compile_probe, older / source, work / "baseline"))
        for build in builds:
            build.result()
    if args.foreground_preview:
        hid = subprocess.check_output(["/usr/sbin/ioreg","-r","-c","IOHIDSystem","-d","1"], text=True)
        idle = re.search(r'"HIDIdleTime"\s*=\s*(\d+)',hid)
        assert idle and int(idle.group(1)) >= 8_000_000_000, "Active input, skipping foreground check"
        print(json.dumps(sample(binary,work,args.bridge.resolve(),False,foreground=True)))
        return
    print(json.dumps(sample(binary, work, args.bridge.resolve(), False)))
    print(json.dumps(sample(binary, work/"long", args.bridge.resolve(), False, True)))
    verify_atomic_bridge(args.bridge.resolve(), work/"atomic")
    if args.baseline:
        variants={"before":work/"baseline","candidate":binary}
        pairs=[]
        for i in range(args.pairs + 1):
            order=list(variants) if i%2==0 else reversed(variants)
            pair={label:sample(variants[label], work/f"{i}-{label}", args.bridge.resolve(), True) for label in order}
            if i:
                pairs.append(pair)
        (work/"paired.json").write_text(json.dumps({"baseline":args.baseline,"settleMs":130,"pairs":pairs},indent=2)+"\n")
    print("PASS populated native item positions, inner focus, and durable multi-row edits")


if __name__ == "__main__":
    main()
