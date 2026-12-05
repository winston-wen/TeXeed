#!/usr/bin/env python3
"""Reproduce the unmodified WPF PdfTests crop fixtures byte for byte."""

import argparse
from pathlib import Path


def fixture(pages: int, content: str, rotation: int = 0, crop: bool = False) -> bytes:
    kids = " ".join(f"{3 + index * 2} 0 R" for index in range(pages))
    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Count {pages} /Kids [{kids}]  >>",
    ]
    crop_box = "/CropBox [10 20 190 280]" if crop else ""
    for index in range(pages):
        objects.extend([
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Rotate {rotation} "
            f"{crop_box} /Resources << >> /Contents {4 + index * 2} 0 R >>",
            f"<< /Length {len(content.encode('ascii'))} >>\nstream\n{content}endstream",
        ])
    output = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(output))
        output.extend(f"{number} 0 obj\n{obj}\nendobj\n".encode("ascii"))
    xref = len(output)
    output.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for offset in offsets:
        output.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    output.extend(f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode("ascii"))
    return bytes(output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    bars = "1 0 0 rg\n40 260 120 12 re f\n0 0 0 rg\n40 230 120 2 re f\n0 0 1 rg\n95 10 10 8 re f\n"
    (output / "body-footer-60.pdf").write_bytes(fixture(60, bars))
    sidecar = "TeXeed layout 1\r\n" + "13156352:19734528:2631270:7893811\r\n" * 60
    (output / "body-footer-60.texeed-layout").write_bytes(sidecar.encode("ascii"))
    (output / "protected-single-path.pdf").write_bytes(fixture(1, "0 0 0 rg 40 250 120 5 re 40 90 120 5 re f"))
    (output / "body-rotated-90.pdf").write_bytes(fixture(1, bars, rotation=90, crop=True))
    (output / "short-page.pdf").write_bytes(fixture(1, "0 0 0 rg 70 260 15 12 re f 95 10 10 8 re f"))


if __name__ == "__main__":
    main()
