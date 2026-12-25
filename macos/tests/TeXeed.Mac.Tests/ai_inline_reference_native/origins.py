"""Run the form metadata fixture against two optimized AppKit probes."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from run import seed


def sample(binary, bridge, narrow=False, verify=False):
    root = Path(tempfile.mkdtemp(dir=binary.parent))
    project, home = root/"project", root/"home"
    seed(project, home)
    file = next(home.glob("ai/projects/*.json"))
    book = json.loads(file.read_text())
    entries = book["Conversations"][0]["Entries"]
    source = dict(Version=1, ConversationId="scenario", ConversationTitle="练习", TurnId="t",
                  TurnNumber=3, FieldId="file1", Purpose="提交答案")
    entries[2:] = [dict(Id="origin", Title="答案.tex", EntryKind="attachment", Number=3,
                        Files=[dict(Name=n, MimeType="text/plain", Base64="YQ==") for n in ("答案.tex","说明.tex")],
                        __texeed_form_attachment_origin_v1=source)]
    file.write_text(json.dumps(book))
    args = [binary, project, "--pasted", "--legacy"]
    if narrow:
        args.append("--narrow")
    if verify:
        args.append("--origin")
    process = subprocess.run(args, env=dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge)),
                             text=True, capture_output=True, timeout=25)
    if process.returncode or "Unable to simultaneously satisfy constraints" in process.stderr:
        raise RuntimeError(f"{root}\\n{process.stderr}")
    if verify:
        for dark in ("true","false"):
            pdf = (project/f"origin-{dark}.pdf").read_bytes()
            assert b"/Font" in pdf and not re.search(rb"/Subtype\s*/Image\b", pdf)
    return json.loads(process.stdout)


if __name__ == "__main__":
    folder, bridge = map(lambda s: Path(s).resolve(),sys.argv[1:])
    for narrow in (False,True):
        print(sample(folder/"probe", bridge, narrow, True),flush=True)
    pairs = []
    for i in range(8):
        runs = {"before":"baseline", "candidate":"probe"}
        pair = {v: sample(folder/runs[v],bridge) for v in (runs if i%2 else reversed(runs))}
        if i:
            pairs.append(pair)
    (folder/"origins.json").write_text(json.dumps(dict(pairs=pairs),indent=2)+"\n")
