"""Swift compiler options for the CI AppKit fixtures."""

import json
import os


def compile_flags(files, directory):
    if os.environ.get("TEXEED_CI_SWIFT_BATCH") != "1":
        return []
    # Without an explicit map, swiftc in batch mode can give the linker
    # different temporary names from the ones used by the frontend.
    objects = directory / "objects"
    objects.mkdir()
    mapping = objects / "outputs.json"
    mapping.write_text(json.dumps({str(p): {"object": str(objects / f"{i}.o")}
                                   for i, p in enumerate(files)}))
    return ["-enable-batch-mode", "-j", str(min(8, os.cpu_count() or 2)),
            "-output-file-map", str(mapping)]
