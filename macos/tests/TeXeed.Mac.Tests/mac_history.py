"""Read archived Mac sources before and after the move into macos/."""
from functools import lru_cache
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[3]
GIT = ["git", "-C", str(ROOT)]


@lru_cache(maxsize=None)
def _tree(revision):
    # Select the subtree by revision rather than assuming the current checkout's layout.
    present = subprocess.run([*GIT, "cat-file", "-e", f"{revision}:macos/src/TeXeed.Mac"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return f"{revision}:macos" if present.returncode == 0 else revision


def archive(revision, *paths):
    """Return an archive command whose members are always relative to the Mac project."""
    return [*GIT, "archive", _tree(revision), "--", *paths]


def source(revision_path):
    """Translate a revision:path spec for git show or git cat-file."""
    revision, path = revision_path.split(":", 1)
    prefix = "macos/" if _tree(revision) != revision else ""
    return f"{revision}:{prefix}{path}"


def list_files(revision, directory):
    return [*GIT, "ls-tree", "-r", "--name-only", _tree(revision), "--", directory]


def export_build(revision, destination):
    """Extract both the native sources and the exact .NET inputs from this revision."""
    nested = _tree(revision) != revision
    paths = ["macos/src"] if nested else ["src"]
    if nested:
        # The initial move preceded the extraction of shared sources and prompts.
        paths.extend(subprocess.check_output([*GIT, "ls-tree", "--name-only", revision,
                                              "--", "shared", "prompts"], text=True).splitlines())
    snapshot = subprocess.check_output([*GIT, "archive", revision, "--", *paths, "Directory.Build.props"])
    subprocess.run(["tar", "-xf", "-", "-C", destination], input=snapshot, check=True)
    return destination / "macos" if nested else destination
