"""Builds the printable Line Follower test track: one SVG per A4 tile and one PDF."""

import os

W, H, LINE = 210.0, 297.0, 20.0  # A4 in mm, 20 mm black line
CX, CY = W / 2, H / 2
K = 0.5523 * 105  # cubic handle length for a 105 mm quarter circle

# Each path: ("M", x, y), ("L", x, y) or ("C", x1, y1, x2, y2, x, y); mm, y down.
TILES = {
    "1_straight": [[("M", CX, H), ("L", CX, 0)]],
    "2_curve_90": [[("M", CX, H), ("L", CX, CY + 105),
                    ("C", CX, CY + 105 - K, W - K, CY, W, CY)]],
    "3_s_curve": [[("M", CX, H), ("L", CX, 260), ("C", CX, 200, 45, 200, 45, CY),
                   ("C", 45, 97, CX, 97, CX, 37), ("L", CX, 0)]],
    "4_gap_40mm": [[("M", CX, H), ("L", CX, CY + 20)], [("M", CX, CY - 20), ("L", CX, 0)]],
    "5_end": [[("M", CX, H), ("L", CX, 120)]],
}


def svg(name, paths):
    d = " ".join(
        " ".join(f"{p[0]}{' '.join(f'{v:g}' for v in p[1:])}" for p in path) for path in paths)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W:g}mm" height="{H:g}mm" '
        f'viewBox="0 0 {W:g} {H:g}">\n'
        f'  <rect width="{W:g}" height="{H:g}" fill="#fff"/>\n'
        f'  <path d="{d}" fill="none" stroke="#000" stroke-width="{LINE:g}"/>\n'
        f'  <text x="6" y="{H - 6:g}" font-family="Helvetica" font-size="3.5" fill="#aaa">'
        f'OpenBot line track {name} - print at 100%</text>\n</svg>\n')


def pdf(tiles):
    pt = 72 / 25.4
    xy = lambda x, y: f"{x * pt:.2f} {(H - y) * pt:.2f}"
    pages = []
    for name, paths in tiles.items():
        ops = [f"{LINE * pt:.2f} w 0 G"]
        for path in paths:
            for p in path:
                if p[0] == "M":
                    ops.append(f"{xy(p[1], p[2])} m")
                elif p[0] == "L":
                    ops.append(f"{xy(p[1], p[2])} l")
                else:
                    ops.append(f"{xy(p[1], p[2])} {xy(p[3], p[4])} {xy(p[5], p[6])} c")
            ops.append("S")
        ops.append(f"BT /F1 10 Tf 0.67 g {xy(6, H - 6)} Td "
                   f"(OpenBot line track {name} - print at 100%) Tj ET")
        pages.append("\n".join(ops).encode())
    n = len(pages)
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
            ("<< /Type /Pages /Kids [%s] /Count %d >>" % (
                " ".join(f"{4 + 2 * i} 0 R" for i in range(n)), n)).encode(),
            b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    for i, stream in enumerate(pages):
        objs.append((f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {W * pt:.2f} {H * pt:.2f}] "
                     f"/Resources << /Font << /F1 3 0 R >> >> /Contents {5 + 2 * i} 0 R >>").encode())
        objs.append(b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream")
    out, offsets = bytearray(b"%PDF-1.4\n"), []
    for i, o in enumerate(objs):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    out += b"".join(b"%010d 00000 n \n" % o for o in offsets)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
    return bytes(out)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    for name, paths in TILES.items():
        with open(os.path.join(here, f"track_{name}.svg"), "w") as f:
            f.write(svg(name, paths))
    with open(os.path.join(here, "line_follower_track.pdf"), "wb") as f:
        f.write(pdf(TILES))
