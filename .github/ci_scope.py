"""Choose CI jobs from the actual merge diff. Keep renames visible on both sides."""
import os
import re
import subprocess
from pathlib import Path


def platforms(paths):
    windows = macos = False
    for path in paths:
        if path.startswith((b"windows/", b"scripts/", b"prototypes/")) or path == b"TeXeed.slnx":
            windows = True
        elif path.startswith(b"macos/"):
            macos = True
        else:
            # Includes shared/, prompts/, examples/, licenses/ and CI changes.
            return True, True
    # Empty changes must not pass the required check without a build.
    return (windows, macos) if windows or macos else (True, True)


def changed_files(base):
    raw = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--"])
    return raw.split(b"\0")[:-1]


def choose(event, ref, base):
    if event == "pull_request":
        if not re.fullmatch("[0-9a-f]{40}", base):
            raise ValueError("Missing PR base")
        return platforms(changed_files(base))
    if event == "workflow_dispatch":
        return True, True
    tag = re.fullmatch(r"refs/tags/(windows|macos)-v[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?", ref)
    if event != "push" or not tag:
        raise ValueError("Unexpected release ref")
    subprocess.run(["git", "merge-base", "--is-ancestor", "HEAD", "origin/main"], check=True)
    return tag[1] == "windows", tag[1] == "macos"


if __name__ == "__main__":
    jobs = choose(os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"], os.environ["PR_BASE"])
    with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
        for name, run in zip(("windows", "macos"), jobs):
            print(f"{name}={str(run).lower()}", file=output)
            print(f"{name}: {'run' if run else 'skip'}")
