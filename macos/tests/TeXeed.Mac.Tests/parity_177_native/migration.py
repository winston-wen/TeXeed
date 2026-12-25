"""Read a previous Bridge's isolated project with a new build and check real Chinese PDF output."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("bridge", type=Path)
parser.add_argument("--previous", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
args.output.mkdir(exist_ok=True, parents=True)
base = Path(tempfile.mkdtemp(dir=args.output)).resolve()
root = base / "项目 测试"
root.mkdir()
main = root / "主文稿.tex"
main.write_text(r"""\documentclass[UTF8,fontset=fandol]{ctexart}
\begin{document}
第一段中文编译成功。
\newpage
第二页中文同步目标。
\newpage
第三页公式 $a+b=c$。
\end{document}
""", encoding="utf-8")
(root / "笔记.md").write_text("# 标题\n", encoding="utf-8")
(root / "入口.tex").write_bytes(main.read_bytes())
profile = base / "home"
profile.mkdir()
env = dict(os.environ, TEXEED_HOME=str(base / "state"), CFFIXED_USER_HOME=str(profile))


def call(command, exe=args.bridge, **fields):
    request = dict(root=str(root), mainPath=str(main), settings=dict(engine="xeLaTeX"),
                   command=command, **fields)
    result = subprocess.run([exe.resolve(strict=True)], input=json.dumps(request), capture_output=True,
                            text=True, timeout=80, env=env, check=True)
    reply = json.loads(result.stdout)
    assert reply["ok"], reply
    return reply["result"]


call("open", args.previous)
cid = call("aiNotebook", args.previous)["activeConversationId"]
draft = "未发送的旧版草稿 🪶"
call("aiDraft", args.previous, conversationId=cid, text=draft)
call("aiAnnotationAdd", args.previous, conversationId=cid, text="旧版批注", annotation=dict(
    kind="source", sources=[dict(file=main.name, startLine=3, endLine=3, text="第一段",
                                 offset=main.read_text().index("第一段"), revision=sha256(main.read_bytes()).hexdigest())]))
references = call("aiNotebook", args.previous)["conversations"][0]["references"]
assert references and references[0]["text"] == "旧版批注"
root = root.rename(base / "改名后")
for name in ["笔记.md", "入口.tex", "主文稿.tex"]:
    main = root / name
    call("open")
    book = call("aiNotebook")
    assert book["activeConversationId"] == cid
    current = next(item for item in book["conversations"] if item["id"] == cid)
    assert current["draft"] == draft and current["references"] == references
    print("PASS conversation, annotation and draft", name)

compiled = call("compile")
(base / "compile.log").write_text(compiled["log"])
assert compiled["success"] and compiled["synctexAvailable"], compiled["diagnostics"]
pdf = compiled["pdfPath"]
print(compiled["engine"], pdf)
for page, line in enumerate((3, 5, 7), 1):
    point = call("forward", pdfPath=pdf, source=dict(path=str(main), line=line, column=1))
    inverse = call("inverse", pdfPath=pdf, point=point)
    assert point["page"] == page and inverse["line"] == line and Path(inverse["path"]).resolve() == main
    print("PASS SyncTeX", line, point["page"], inverse["line"])

subprocess.run(["swift", "-e", """
import PDFKit
let pdf = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
precondition(pdf.pageCount == 3)
for (i, target) in ["第一段", "第二页", "第三页"].enumerated() {
    let text = pdf.page(at: i)!.string!
    precondition(text.contains(target))
    print("PASS PDFKit", target)
}
""", pdf], check=True)

# The same project can publish a second entry with chapters. A subsequent
# failed build must not overwrite either preview with partial TeX output.
first = Path(pdf)
snapshot = first.read_bytes()
main = root / "入口.tex"
chapter = root / "分章.tex"
chapter.write_text("来自分章的第二份文稿。\n", encoding="utf-8")
main.write_text(r"""\documentclass[UTF8,fontset=fandol]{ctexart}
\begin{document}
\input{分章}
\end{document}
""", encoding="utf-8")
call("open")
second = call("compile")
assert second["success"], second["diagnostics"]
other = Path(second["pdfPath"])
backup = other.read_bytes()
assert other != first and snapshot != backup and first.read_bytes() == snapshot
chapter.write_text(r"\TeXeedUndefinedControlSequence" + "\n", encoding="utf-8")
failure = call("compile")
assert not failure["success"] and failure["diagnostics"]
assert first.read_bytes() == snapshot and other.read_bytes() == backup
print("PASS independent outputs, included chapter, diagnostics and previous successful PDFs")
