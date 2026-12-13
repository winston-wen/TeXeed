#!/usr/bin/env python3
"""Exercise the populated AppKit lists, native input, and persistence via the local bridge."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def png():
    def chunk(kind, contents):
        return struct.pack(">I", len(contents)) + kind + contents + struct.pack(">I", zlib.crc32(kind + contents))
    header = struct.pack(">IIBBBBB", 36, 16, 8, 2, 0, 0, 0)
    bitmap = zlib.compress((b"\0" + b"\x33\x66\xcc" * 36) * 16)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", bitmap) + chunk(b"IEND", b"")


def seed(project, home, long_source=False):
    project.mkdir(parents=True)
    (project / "main.tex").write_text("合成源文")
    thumb = png()
    (project / "thumb.png").write_bytes(thumb)
    base = base64.b64encode(thumb).decode()
    raw = [
        {"Id":"ref-source","EntryKind":"reference","Title":"main.tex · 源码批注","Question":"源码批注","Number":1,
         "Sources":[{"File":"main.tex","StartLine":1,"EndLine":1,"Offset":0,"Text":"合成源文","Revision":"0"*64}]},
        {"Id":"ref-pdf","EntryKind":"reference","Title":"PDF 第 1 页","Question":"PDF 批注","Number":2,
         "PdfBlocks":[{"Page":page,"X":3,"Y":4,"Width":36,"Height":16,"ImageBase64":base} for page in (2,2,1)]},
        {"Id":"att-file","EntryKind":"attachment","Title":"sample.txt","Number":3,
         "Files":[{"Name":"sample.txt","MimeType":"text/plain","Base64":"ZGF0YQ=="}]},
        {"Id":"att-folder","EntryKind":"attachment","Title":"参考资料","Number":4,
         "Files":[{"Name":"参考资料/one.txt","FolderPath":"参考资料/","MimeType":"text/plain","Base64":"ZGF0YQ=="}]},
        {"Id":"att-image","EntryKind":"attachment","Title":"thumb.png","Number":5,
         "Files":[{"Name":"thumb.png","MimeType":"image/png","Base64":base}]}
    ]
    if long_source:
        raw[0]["Sources"][0].update(EndLine=20,Text="\n".join(f"第{i}行" for i in range(1,21)))
    index = home / "ai/projects" / (sha256(str(project).upper().encode()).hexdigest().upper() + ".json")
    index.parent.mkdir(parents=True)
    index.write_text(json.dumps({"ActiveConversationId":"scenario","Conversations":[
        {"Id":"scenario","Title":"复测夹具","Draft":"主草稿不动","Permission":2,"Entries":raw}
    ]}, ensure_ascii=False))


def compile_probe(sources, binary):
    subprocess.run(["swiftc","-swift-version","5","-O","-whole-module-optimization","-parse-as-library",
                    *sorted(p for p in sources.glob("*.swift") if p.name != "AppDelegate.swift"),
                    HERE/"Probe.swift","-o",binary], check=True, timeout=180)


def sample(binary, folder, bridge, measure, long_source=False):
    folder.mkdir(exist_ok=True)
    project, home = folder/"project", folder/"home"
    seed(project, home, long_source)
    env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge))
    result = subprocess.run([binary, project, *(["--measure-only"] if measure else []), *(["--long"] if long_source else [])], env=env,
                            capture_output=True, text=True, timeout=30)
    (folder/"probe.log").write_text(result.stderr)
    (folder/"geometry.json").write_text(result.stdout)
    if result.returncode or "Unable to simultaneously satisfy constraints" in result.stderr:
        raise RuntimeError(result.stderr)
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
    print("PASS invalid multi-row batch is atomic; appending and text-only edits preserve saved images")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "artifacts/macos-inline-reference")
    parser.add_argument("--binary", type=Path)
    parser.add_argument("--baseline")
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
            archive = subprocess.check_output(["git","archive",args.baseline,str(source)],cwd=ROOT)
            subprocess.run(["tar","-xf","-","-C",older],input=archive,check=True)
            builds.append(pool.submit(compile_probe, older / source, work / "baseline"))
        for build in builds:
            build.result()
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
