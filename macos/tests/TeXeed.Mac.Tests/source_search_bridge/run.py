#!/usr/bin/env python3
"""Verify the sourceMatches bridge against the Windows TeXeed search fixture."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, required=True, help="Directory containing the Windows fixture and manifest")
    args = parser.parse_args()
    bridge = args.bridge.resolve()
    manifest = json.loads((args.fixture / "manifest.json").read_text(encoding="utf-8"))
    main_path, other_path = (args.fixture / name for name in ("main.tex", "other.tex"))
    original = {file: file.read_bytes() for file in (main_path, other_path)}
    for file, data in original.items():
        expected = manifest["files"][file.name]
        assert len(data) == expected["bytes"] and hashlib.sha256(data).hexdigest() == expected["sha256"], file
    main_text, other_text = (original[file].decode("utf-8") for file in (main_path, other_path))

    with tempfile.TemporaryDirectory(prefix="texeed-source-search-") as scratch:
        home = Path(scratch) / "core"
        env = dict(os.environ, TEXEED_HOME=str(home))

        def search(text, query, options=None, replacement=None):
            request = {"command": "sourceMatches", "text": text, "query": query}
            if options is not None:
                request["sourceSearchOptions"] = options
            if replacement is not None:
                request["sourceSearchReplacement"] = replacement
            process = subprocess.run(
                [bridge], input=json.dumps(request, ensure_ascii=False), text=True, encoding="utf-8",
                capture_output=True, check=True, timeout=6, cwd=scratch, env=env,
            )
            reply = json.loads(process.stdout)
            assert reply["ok"], reply
            return reply["result"]

        def matches(text, query, expected, options=None, replacement=None):
            result = search(text, query, options, replacement)
            actual = [(m["offset"], m["length"], m["replacement"]) for m in result["matches"]]
            assert result["error"] is None and actual == expected, (query, expected, result)

        def failure(text, query, expected, replacement=None):
            result = search(text, query, {"regex": True}, replacement)
            assert result["matches"] == [] and result["error"] and expected in result["error"], result

        matches(main_text, "cat", [(i, 3, None) for i in (57, 61, 66, 73, 77)])
        matches(main_text, "cat", [(i, 3, None) for i in (57, 66, 73)], {"caseSensitive": True})
        matches(main_text, "cat", [(i, 3, None) for i in (57, 61, 73, 77)], {"wholeWords": True})
        matches(main_text, "cat", [(i, 3, None) for i in (57, 73)], {"caseSensitive": True, "wholeWords": True})
        matches(other_text, "cat", [(i, 3, None) for i in (2, 6, 18, 22)], {"wholeWords": True})
        for kind in ("regexNumeric", "regexNamed"):
            rule = manifest[kind]
            expected = [(83, 4, "12:a"), (88, 6, "34:bee"), (95, 3, "7:c"), (99, 4, "99:A"), (106, 4, "42:z")]
            matches(main_text, rule["search"], expected, {"regex": True}, rule["replacement"])
            matches(main_text, rule["search"], [m for m in expected if m[0] != 99],
                    {"regex": True, "caseSensitive": True}, rule["replacement"])
        matches("cat", "cat", [(0, 3, "$&$1${name}")], replacement="$&$1${name}")
        matches("cat", "cat", [(0, 3, "")], replacement="")
        matches("[cat].", "[cat].", [(0, 6, None)])
        matches("a\r\nb\n", "^", [(i, 0, "►") for i in (0, 3, 5)], {"regex": True}, "►")
        matches("a\r\nb\n", "$", [(i, 0, None) for i in (2, 4, 5)], {"regex": True})
        matches("a\r\nb\n", "^", [(i, 0, None) for i in (0, 3)], {"regex": True, "wholeWords": True})
        matches("", "^", [(0, 0, None)], {"regex": True})
        matches("", "^", [], {"regex": True, "wholeWords": True})
        matches("cat", "", [], {"regex": True}, "x")
        matches("e\u0301alpha 😀alpha 𐐀alpha alpha_ alpha +alpha", "alpha",
                [(i, 5, None) for i in (2, 10, 31, 38)], {"wholeWords": True})
        matches("😀", "(?=.)", [(0, 0, None)], {"regex": True, "wholeWords": True})
        matches("x+- ! ++", "+", [], {"wholeWords": True})
        matches("a\x01b", "\x01", [(1, 1, None)], {"wholeWords": True})
        matches(" cat ", " ", [], {"wholeWords": True})
        failure(main_text, "(", "查找表达式无效", "x")
        failure("a 😀", ".", "不完整的 Unicode", "$&$&")
        failure("red\n" + "a" * 50 + "!", r"red|^(a+)+$", "查找超时", "changed")

        assert not home.exists(), "Search created app state"
    assert all(file.read_bytes() == data for file, data in original.items()), "Search changed the Windows fixture"
    print("PASS source search UTF-16 offsets, document scope, flags, .NET replacements, bounds, timeout, and no writes.")


if __name__ == "__main__":
    main()
