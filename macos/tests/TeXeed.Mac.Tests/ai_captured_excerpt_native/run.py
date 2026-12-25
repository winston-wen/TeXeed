#!/usr/bin/env python3
"""Replay KUMA's four ambiguous legacy anchors through the production reader."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import plistlib
import shutil
import subprocess
import tempfile
import time
import zlib
from struct import pack

sys.path.append(str(Path(__file__).resolve().parents[1]))
import mac_history

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SOURCES = Path("src/TeXeed.Mac/Sources/TeXeedMac")
TEXT = "旧句写道，春雨沿着旧河岸缓慢落下。岸边的石阶留下清晰的水痕，远处的灯火还没有亮起。第二段简记这一次批注保存时的语句。"
INLINE = "旧式的前文 $x+1$ 后面仍有普通中文。"
DISPLAY = r"\frac{a}{b}=2"
IMAGE = "旧插图蓝方块"
STAMP = "2026-12-07T11:50:00Z"


def digest(text):
    return sha256(text.encode()).hexdigest().upper()


def seed(project, core):
    asset = project / 'legacy-square.png'
    def chunk(kind, payload):
        return pack('>I', len(payload)) + kind + payload + pack('>I', zlib.crc32(kind + payload))
    asset.write_bytes(b'\x89PNG\r\n\x1a\n' +
                      chunk(b'IHDR', pack('>IIBBBBB', 80, 48, 8, 2, 0, 0, 0)) +
                      chunk(b'IDAT', zlib.compress((b'\0' + bytes((70,130,180)) * 80) * 48)) + chunk(b'IEND', b''))
    captured = {"old-text": TEXT+"\n\n另一个未入选段落仍属于同一片段。",
                "old-inline": INLINE, "old-display": f"$$\n{DISPLAY}\n$$",
                "old-image": f"![{IMAGE}](legacy-square.png)", "independent": "另一个片段的初稿。"}
    second = {**captured, "independent": "另一个片段在第二版发生修改。"}
    latest = {**second, "old-text": "最新句：改为记录午后的新位置。\n\n另一个未入选段落仍属于同一片段。",
              "old-inline": "新版说明 $y+3$ 使用不同的内容。", "old-display": "$$\n\\frac{c}{d}=5\n$$",
              "old-image": "新的说明文字替代了旧图。"}
    def rev(id, sources):
        return dict(Id=id, Author="ai" if id=="original" else "user", At=STAMP, Sources=sources,
                    Rows=[dict(Id=f"{key}/{n}", SegmentId=key, Text=text, Level=0, Links=[])
                          for key, value in sources.items() for n, text in enumerate(value.split("\n\n"))])
    def turn(id, question, answer):
        return dict(Id=id, Question=question, Prompt=question, Answer=answer, SentAt=STAMP, AnsweredAt=STAMP, CreatedAt=STAMP)
    source = turn("source", "提供四种合成旧引文来源。", "\n\n".join(latest.values()))
    source["Segments"] = [dict(Id=id, Kind="final", Text=text, CreatedAt=STAMP) for id,text in latest.items()]
    source["RevisionHistory"] = [rev("original", captured), rev("edit-other", second), rev("edit-excerpt", latest)]
    citing = turn("receipt", "保留旧版引用的四条合成批注。", "合成回执。")
    quoting = [(TEXT, {}), (INLINE, dict(PreviewParts=[dict(Kind="text", Text="旧式的前文 "),
            dict(Kind="formula", Text="x+1", Display=False), dict(Kind="text", Text=" 后面仍有普通中文。")])),
            ("$$"+DISPLAY+r"\tag{1}$$", dict(PreviewKind="formula", PreviewSource=DISPLAY, PreviewNumber="1",
                PreviewParts=[dict(Kind="formula", Text=DISPLAY, Display=True, CopyTex=DISPLAY+r"\tag{1}")])),
            (IMAGE, dict(PreviewKind="image", PreviewSource=IMAGE, PreviewImageUri=asset.as_uri()))]
    citing["SentAnnotations"] = [dict(Id=key, Title="历史批注", Question="", State="已完成",
        AnswerAnchor=dict(TurnId="source", SegmentId=key, Offset=0, Length=len(quote), Quote=quote,
                          Revision=digest(captured[key]), TextOffset=0, **extra),
        __texeed_session_excerpt_v1=dict(Version=1, SourceConversationId="root"))
        for key,(quote,extra) in zip(captured, quoting)]
    store = core / "ai/projects" / (digest(str(project).upper()) + ".json")
    store.parent.mkdir(parents=True)
    store.write_text(json.dumps(dict(ActiveConversationId="root",
        Conversations=[dict(Id="root", Title="隔离合成旧引文", Draft="保留未发草稿", Turns=[source,citing])]), ensure_ascii=False))
    return store


def build(directory, revision=None):
    source = directory / SOURCES
    directory.mkdir()
    if revision:
        archive = subprocess.check_output(mac_history.archive(revision, str(SOURCES)),cwd=ROOT)
        subprocess.run(["tar","-xf","-","-C",directory],input=archive,check=True)
    else:
        shutil.copytree(ROOT / SOURCES, source)
    delegate = source / "AppDelegate.swift"
    delegate.write_text(delegate.read_text().replace("@main struct TeXeedMain", "struct TeXeedMain", 1))
    app = directory / "ExcerptProbe.app/Contents"
    binary = app / "MacOS/ExcerptProbe"
    binary.parent.mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="org.texeed.ExcerptProbe",
        CFBundleExecutable=binary.name,CFBundlePackageType="APPL")))
    fonts = app / "Resources/Assets/Fonts"
    fonts.mkdir(parents=True)
    shutil.copy2(ROOT / "src/TeXeed.App/Assets/Fonts/IBMPlexSans-Regular.otf", fonts)
    shutil.copy2(HERE/"Probe.swift",directory/"Probe.swift")
    subprocess.run(["swiftc","-swift-version","5","-O","-j","5","-parse-as-library",
        *map(str,sorted(source.glob("*.swift"))),str(directory/"Probe.swift"),"-o",str(binary)],check=True,timeout=220)
    return binary


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge",type=Path,required=True)
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("--pairs",type=int,default=0)
    parser.add_argument("--baseline",default="9d565bb9")
    parser.add_argument("--reuse",type=Path)
    parser.add_argument("--foreground",action="store_true")
    parser.add_argument("--mixed-focus",action="store_true")
    args=parser.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    run=Path(tempfile.mkdtemp(prefix="run-",dir=args.output.resolve()))
    print("Evidence:",run,flush=True)
    if args.reuse:
        b,c=(args.reuse / name / "ExcerptProbe.app/Contents/MacOS/ExcerptProbe" for name in ("baseline","candidate"))
    else:
        with ThreadPoolExecutor(max_workers=2) as workers:
            old=workers.submit(build,run/"baseline",args.baseline)
            new=workers.submit(build,run/"candidate")
            b,c=old.result(),new.result()
    def exercise(name,binary,step,focus=False):
        folder=run / f"{step}-{name}"
        home=folder/"home"; project=folder/"project"; core=folder/"core"
        home.mkdir(parents=True); project.mkdir()
        store=seed(project,core)
        before=json.loads(store.read_text())
        options = ["--foreground", "--mixed-focus"] if args.mixed_focus else ["--foreground"] if focus else []
        passed=subprocess.run([binary,project,name,*options],text=True,
            capture_output=True,timeout=35,env={**os.environ,"TEXEED_HOME":str(core),"CFFIXED_USER_HOME":str(home),
                "TEXEED_MAC_BRIDGE":str(args.bridge.resolve())})
        (folder/"probe.log").write_text(passed.stdout+passed.stderr)
        if passed.returncode:
            print(passed.stderr,flush=True)
            passed.check_returncode()
        after=json.loads(store.read_text())
        if args.mixed_focus:
            time.sleep(0.25)  # Allow the previously active app to regain activation between samples.
        prior, saved = before["Conversations"][0], after["Conversations"][0]
        assert prior["Draft"] == saved["Draft"]
        # The normal store serializes default row metadata and normalizes UTC timestamps.
        def history_payload(session):
            return [(v["Id"], v["Author"], datetime.fromisoformat(v["At"]), v["Sources"],
                     [{key: row[key] for key in ("Id", "SegmentId", "Text", "Level", "Links")}
                      for row in v["Rows"]]) for v in session["Turns"][0]["RevisionHistory"]]
        assert history_payload(prior) == history_payload(saved)
        assert [x["AnswerAnchor"] for x in prior["Turns"][1]["SentAnnotations"]] == [
            x["AnswerAnchor"] for x in saved["Turns"][1]["SentAnnotations"]]
        return json.loads(passed.stdout)
    functional={k:exercise(k,h,"functional",args.foreground and k=="candidate") for k,h in [("baseline",b),("candidate",c)]}
    print("PASS mixed modeless focus" if args.mixed_focus else "PASS native capture layouts",flush=True)
    paired=[]
    for i in range(args.pairs):
        paired.append({k:exercise(k,h,str(i)) for k,h in [("baseline",b),("candidate",c)][::(-1 if i%2 else 1)]})
        print(f"Pair {i+1}/{args.pairs}",flush=True)
    (run/"native.json").write_text(json.dumps(dict(baseline=args.baseline, functional=functional, paired=paired),
                                              ensure_ascii=False,indent=2)+"\n")


if __name__=="__main__":
    main()
