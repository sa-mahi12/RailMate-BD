#!/usr/bin/env python3
"""Draw the RailMate BD entity-relationship diagram.

Input:  docs/architecture/schema.json  (the live `public` schema, transcribed
        from pg_catalog on the hosted project; see the file's own "note").
Output: docs/architecture/erd.pdf      vector PDF, A2 landscape, 2 pages:
                                       1 = the diagram, 2 = the FK list
        docs/architecture/erd.svg      the diagram as standalone SVG
        assets/data/erd-layout.json    the same layout for the in-app viewer

Standard library only, no network. Run from the repo root:

    python scripts/generate_erd.py

The PDF is written by hand (Helvetica base-14 fonts, uncompressed content
streams) so the artifact is fully reproducible from source and needs no
third-party toolchain. Regenerate it whenever the schema changes, and keep
docs/architecture/schema.json in step with supabase/migrations/.
"""

from __future__ import annotations

import json
import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCHEMA = os.path.join(ROOT, "docs", "architecture", "schema.json")
OUT_PDF = os.path.join(ROOT, "docs", "architecture", "erd.pdf")
OUT_SVG = os.path.join(ROOT, "docs", "architecture", "erd.svg")
OUT_LAYOUT = os.path.join(ROOT, "assets", "data", "erd-layout.json")

# A2 landscape, in PostScript points (594 x 420 mm).
PAGE_W = 1684.0
PAGE_H = 1191.0
MARGIN = 40.0
HEADER_H = 74.0
COLS = 5
ROWS = 6
COL_W = (PAGE_W - 2 * MARGIN) / COLS
ROW_H = (PAGE_H - 2 * MARGIN - HEADER_H) / ROWS
BOX_W = COL_W - 16
BOX_GUTTER = 8.0

TITLE_BAR = 17.0
ROW_H_LINE = 9.7
FONT_TITLE = 8.0
FONT_ROW = 6.8

INK = (0.10, 0.16, 0.20)
MUTED = (0.42, 0.50, 0.54)
LINE = (0.55, 0.62, 0.66)
PAPER = (1.0, 1.0, 1.0)

GROUP_COLORS = {
    "external": (0.62, 0.15, 0.18),
    "identity": (0.05, 0.35, 0.40),
    "rail": (0.10, 0.55, 0.36),
    "board": (0.16, 0.38, 0.72),
    "moderation": (0.80, 0.42, 0.10),
    "verification": (0.48, 0.28, 0.66),
    "views": (0.42, 0.44, 0.48),
}


def tint(color, amount):
    """Mix a colour towards white; amount 0 = colour, 1 = white."""
    return tuple(c + (1.0 - c) * amount for c in color)


# --------------------------------------------------------------------------
# Layout
# --------------------------------------------------------------------------


def parse_column(line):
    """'user_id uuid pk' -> dict(name, type, pk, uq)."""
    parts = line.split()
    name = parts[0]
    ctype = parts[1] if len(parts) > 1 else ""
    flags = set(parts[2:])
    return {"name": name, "type": ctype, "pk": "pk" in flags, "uq": "uq" in flags}


def build_layout(schema):
    boxes = []
    # A relation may pin itself to a cell (row, col) so a heavily referenced
    # table such as auth.users can sit near the middle of the page. The rest
    # fill the remaining cells in reading order.
    used = set()
    for relation in schema["relations"]:
        cell = relation.get("cell")
        if cell:
            used.add(tuple(cell))
    cursor = 0
    for relation in schema["relations"]:
        cell = relation.get("cell")
        if cell:
            row, col = cell
        else:
            while (cursor // COLS, cursor % COLS) in used:
                cursor += 1
            row, col = divmod(cursor, COLS)
            used.add((row, col))
            cursor += 1
        x = MARGIN + col * COL_W + BOX_GUTTER
        y = MARGIN + HEADER_H + row * ROW_H + 4
        columns = [parse_column(c) for c in relation["columns"]]
        height = TITLE_BAR + len(columns) * ROW_H_LINE + 5
        rows = []
        for i, column in enumerate(columns):
            rows.append(
                dict(
                    column,
                    y=y + TITLE_BAR + ROW_H_LINE * i + 6.8,
                )
            )
        if relation.get("note"):
            rows.append(
                {
                    "name": relation["note"],
                    "type": "",
                    "pk": False,
                    "uq": False,
                    "note": True,
                    "y": y + TITLE_BAR + ROW_H_LINE * len(columns) + 6.8,
                }
            )
            height += ROW_H_LINE
        boxes.append(
            {
                "name": relation["name"],
                "kind": relation["kind"],
                "group": relation["group"],
                "x": x,
                "y": y,
                "w": BOX_W,
                "h": height,
                "rows": rows,
            }
        )

    by_name = {b["name"]: b for b in boxes}

    def anchor(box, column):
        for row in box["rows"]:
            if row["name"] == column:
                return row["y"]
        return box["y"] + box["h"] / 2

    edges = []
    for child_table, child_col, parent_table, parent_col in schema["foreignKeys"]:
        src = by_name[child_table]
        dst = by_name[parent_table]
        y_src = anchor(src, child_col)
        y_dst = anchor(dst, parent_col)
        if dst["x"] >= src["x"] + src["w"]:
            a = (src["x"] + src["w"], y_src)
            b = (dst["x"], y_dst)
        elif dst["x"] + dst["w"] <= src["x"]:
            a = (src["x"], y_src)
            b = (dst["x"] + dst["w"], y_dst)
        elif dst["y"] >= src["y"] + src["h"]:
            a = (src["x"] + src["w"] / 2, src["y"] + src["h"])
            b = (dst["x"] + dst["w"] / 2, dst["y"])
        else:
            a = (src["x"] + src["w"] / 2, src["y"])
            b = (dst["x"] + dst["w"] / 2, dst["y"] + dst["h"])
        edges.append(
            {
                "child": child_table + "." + child_col,
                "parent": parent_table + "." + parent_col,
                "x1": round(a[0], 2),
                "y1": round(a[1], 2),
                "x2": round(b[0], 2),
                "y2": round(b[1], 2),
            }
        )
    return boxes, edges


# --------------------------------------------------------------------------
# Drawing primitives shared by the PDF and SVG writers
# --------------------------------------------------------------------------


class Canvas:
    def __init__(self):
        self.ops = []

    def rect(self, x, y, w, h, fill=None, stroke=None, lw=0.7, dash=None):
        self.ops.append(("rect", x, y, w, h, fill, stroke, lw, dash))

    def line(self, x1, y1, x2, y2, color, lw=0.55, dash=None):
        self.ops.append(("line", x1, y1, x2, y2, color, lw, dash))

    def arrow_head(self, x1, y1, x2, y2, color, size=4.6):
        angle = math.atan2(y2 - y1, x2 - x1)
        for delta in (math.radians(150), math.radians(-150)):
            self.line(
                x2,
                y2,
                x2 + size * math.cos(angle + delta),
                y2 + size * math.sin(angle + delta),
                color,
                0.55,
            )

    def text(self, x, y, s, size=7.0, bold=False, color=INK):
        self.ops.append(("text", x, y, s, size, bold, color))


def pdf_escape(s):
    out = []
    for ch in s:
        if ch in "()\\":
            out.append("\\" + ch)
        elif 32 <= ord(ch) < 127:
            out.append(ch)
        else:
            out.append("?")
    return "".join(out)


def fmt(n):
    return ("%.3f" % n).rstrip("0").rstrip(".") or "0"


def canvas_to_pdf_stream(canvas):
    parts = []
    for op in canvas.ops:
        if op[0] == "rect":
            _, x, y, w, h, fill, stroke, lw, dash = op
            py = PAGE_H - y - h
            parts.append("q")
            if dash:
                parts.append("[%s] 0 d" % " ".join(fmt(v) for v in dash))
            if fill:
                parts.append("%s %s %s rg" % tuple(fmt(v) for v in fill))
            if stroke:
                parts.append("%s %s %s RG" % tuple(fmt(v) for v in stroke))
                parts.append("%s w" % fmt(lw))
            parts.append("%s %s %s %s re" % (fmt(x), fmt(py), fmt(w), fmt(h)))
            if fill and stroke:
                parts.append("B")
            elif fill:
                parts.append("f")
            else:
                parts.append("S")
            parts.append("Q")
        elif op[0] == "line":
            _, x1, y1, x2, y2, color, lw, dash = op
            parts.append("q")
            parts.append("%s %s %s RG" % tuple(fmt(v) for v in color))
            parts.append("%s w 1 J" % fmt(lw))
            if dash:
                parts.append("[%s] 0 d" % " ".join(fmt(v) for v in dash))
            parts.append(
                "%s %s m %s %s l S"
                % (fmt(x1), fmt(PAGE_H - y1), fmt(x2), fmt(PAGE_H - y2))
            )
            parts.append("Q")
        elif op[0] == "text":
            _, x, y, s, size, bold, color = op
            font = "F2" if bold else "F1"
            parts.append("BT")
            parts.append("/%s %s Tf" % (font, fmt(size)))
            parts.append("%s %s %s rg" % tuple(fmt(v) for v in color))
            parts.append("1 0 0 1 %s %s Tm" % (fmt(x), fmt(PAGE_H - y)))
            parts.append("(%s) Tj" % pdf_escape(s))
            parts.append("ET")
    return "\n".join(parts)


def svg_escape(s):
    return (
        s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    )


def canvas_to_svg(canvas, width, height):
    out = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" '
        'viewBox="0 0 %s %s" font-family="Helvetica, Arial, sans-serif">'
        % (fmt(width), fmt(height), fmt(width), fmt(height)),
        '<rect x="0" y="0" width="%s" height="%s" fill="#ffffff"/>'
        % (fmt(width), fmt(height)),
    ]
    for op in canvas.ops:
        if op[0] == "rect":
            _, x, y, w, h, fill, stroke, lw, dash = op
            attrs = ['x="%s"' % fmt(x), 'y="%s"' % fmt(y)]
            attrs.append('width="%s" height="%s"' % (fmt(w), fmt(h)))
            attrs.append(
                'fill="%s"' % ("none" if not fill else svg_color(fill))
            )
            if stroke:
                attrs.append('stroke="%s" stroke-width="%s"' % (svg_color(stroke), fmt(lw)))
            if dash:
                attrs.append(
                    'stroke-dasharray="%s"' % " ".join(fmt(v) for v in dash)
                )
            out.append("<rect %s/>" % " ".join(attrs))
        elif op[0] == "line":
            _, x1, y1, x2, y2, color, lw, dash = op
            attrs = [
                'x1="%s" y1="%s" x2="%s" y2="%s"' % (fmt(x1), fmt(y1), fmt(x2), fmt(y2)),
                'stroke="%s" stroke-width="%s"' % (svg_color(color), fmt(lw)),
                'stroke-linecap="round"',
            ]
            if dash:
                attrs.append(
                    'stroke-dasharray="%s"' % " ".join(fmt(v) for v in dash)
                )
            out.append("<line %s/>" % " ".join(attrs))
        elif op[0] == "text":
            _, x, y, s, size, bold, color = op
            out.append(
                '<text x="%s" y="%s" font-size="%s" fill="%s"%s>%s</text>'
                % (
                    fmt(x),
                    fmt(y),
                    fmt(size),
                    svg_color(color),
                    ' font-weight="bold"' if bold else "",
                    svg_escape(s),
                )
            )
    out.append("</svg>")
    return "\n".join(out)


def svg_color(color):
    return "#%02x%02x%02x" % tuple(int(round(c * 255)) for c in color)


# --------------------------------------------------------------------------
# Page 1: the diagram
# --------------------------------------------------------------------------


def draw_legend(canvas, x, y, schema):
    canvas.text(x, y, "LEGEND", 6.8, True, MUTED)
    entries = [
        ("table", "table"),
        ("view", "view"),
        ("external", "external schema"),
        ("edge", "foreign key (child to parent)"),
    ]
    cursor = y + 12
    for kind, label in entries:
        if kind == "external":
            canvas.rect(x, cursor - 6, 9, 7, tint(GROUP_COLORS["external"], 0.85),
                        GROUP_COLORS["external"], 0.7, dash=(2, 1.4))
        elif kind == "view":
            canvas.rect(x, cursor - 6, 9, 7, tint(GROUP_COLORS["views"], 0.85),
                        GROUP_COLORS["views"], 0.7, dash=(2, 1.4))
        elif kind == "edge":
            canvas.line(x, cursor - 2.5, x + 9, cursor - 2.5, INK, 0.55)
            canvas.arrow_head(x, cursor - 2.5, x + 9, cursor - 2.5, INK, 3.4)
        else:
            canvas.rect(x, cursor - 6, 9, 7, tint(GROUP_COLORS["identity"], 0.88),
                        GROUP_COLORS["identity"], 0.7)
        canvas.text(x + 13, cursor, label, 6.8, False, INK)
        cursor += 10.5


def draw_page_one(schema, boxes, edges, page_count):
    canvas = Canvas()
    tables = sum(1 for r in schema["relations"] if r["kind"] == "table")
    views = sum(1 for r in schema["relations"] if r["kind"] == "view")

    canvas.text(MARGIN, 44, "RailMate BD - entity-relationship diagram", 15.0, True, INK)
    canvas.text(
        MARGIN,
        62,
        "Hosted Supabase project %s, schema public - %d tables, %d views, %d foreign keys "
        "- captured %s"
        % (
            schema["supabaseProject"],
            tables,
            views,
            len(schema["foreignKeys"]),
            schema["capturedOn"],
        ),
        8.2,
        False,
        MUTED,
    )
    draw_legend(canvas, PAGE_W - MARGIN - 190, 28, schema)

    # Lines first so boxes hide the parts that pass under them.
    for edge in edges:
        canvas.line(edge["x1"], edge["y1"], edge["x2"], edge["y2"], LINE, 0.55)
        canvas.arrow_head(edge["x1"], edge["y1"], edge["x2"], edge["y2"], LINE, 4.2)

    for box in boxes:
        color = GROUP_COLORS[box["group"]]
        dashed = (3, 2) if box["kind"] in ("view", "external") else None
        canvas.rect(box["x"], box["y"], box["w"], box["h"], PAPER, color, 0.8, dashed)
        canvas.rect(
            box["x"],
            box["y"],
            box["w"],
            TITLE_BAR,
            tint(color, 0.86),
            color,
            0.8,
            dashed,
        )
        label = box["name"]
        suffix = ""
        if box["kind"] == "view":
            suffix = "  (view)"
        elif box["kind"] == "external":
            suffix = "  (external)"
        canvas.text(box["x"] + 5, box["y"] + 11.6, label + suffix, FONT_TITLE, True, color)
        for row in box["rows"]:
            if row.get("note"):
                canvas.text(box["x"] + 5, row["y"], row["name"], FONT_ROW - 0.4, False, MUTED)
                continue
            canvas.text(box["x"] + 5, row["y"], row["name"], FONT_ROW, row["pk"], INK)
            canvas.text(box["x"] + 118, row["y"], row["type"], FONT_ROW, False, MUTED)
            tag_x = box["x"] + box["w"] - 26
            if row["pk"]:
                canvas.text(tag_x, row["y"], "PK", FONT_ROW - 0.8, False, color)
            elif row["uq"]:
                canvas.text(tag_x, row["y"], "UQ", FONT_ROW - 0.8, False, MUTED)

    canvas.text(
        MARGIN,
        PAGE_H - 22,
        "DEMONSTRATION ONLY - no real fares, payments or availability. Generated by "
        "scripts/generate_erd.py from the live catalog; edit the script, not this PDF. "
        "Page %d of %d."
        % (1, page_count),
        6.8,
        False,
        MUTED,
    )
    return canvas


# --------------------------------------------------------------------------
# Page 2: relationship list + how to read it
# --------------------------------------------------------------------------


def draw_page_two(schema, boxes, page_count):
    canvas = Canvas()
    canvas.text(MARGIN, 44, "Relationships (foreign keys)", 15.0, True, INK)
    canvas.text(
        MARGIN,
        62,
        "%d constraints read from pg_constraint at the same time as the diagram. "
        "Each line joins a child column to the parent row it points at."
        % len(schema["foreignKeys"]),
        8.2,
        False,
        MUTED,
    )

    rows = [
        "%s.%s  ->  %s.%s" % (c_t, c_c, p_t, p_c)
        for c_t, c_c, p_t, p_c in schema["foreignKeys"]
    ]
    per_column = (len(rows) + 1) // 2
    column_x = [MARGIN, MARGIN + 430]
    top = 96.0
    for i, row in enumerate(rows):
        col = i // per_column
        line_no = i % per_column
        canvas.text(column_x[col], top + line_no * 11.2, row, 7.6, False, INK)

    # Group index: which boxes belong to which area of page 1.
    group_x = MARGIN + 880
    canvas.text(group_x, 96, "TABLES BY AREA (page 1)", 7.6, True, MUTED)
    cursor = 114.0
    for name, description in schema["groups"].items():
        members = [b["name"] for b in boxes if b["group"] == name]
        if not members:
            continue
        color = GROUP_COLORS[name]
        canvas.rect(group_x, cursor - 6, 7, 7, tint(color, 0.85), color, 0.7)
        canvas.text(group_x + 12, cursor, description, 7.4, True, INK)
        cursor += 11.2
        canvas.text(group_x + 12, cursor, ", ".join(members), 7.0, False, MUTED)
        cursor += 16.0

    notes_x = group_x
    notes_y = cursor + 14
    canvas.text(notes_x, notes_y, "HOW TO READ IT", 7.6, True, MUTED)
    notes = [
        "Boxes are relations; dashed borders are the two views",
        "and the external auth table.",
        "PK = primary key, UQ = single-column unique.",
        "A line runs from the child column to the parent column",
        "and the arrow head sits on the parent side.",
        "Composite primary keys list every key column.",
        "public_post_stats and public_profile_cards are read-only;",
        "nothing writes through them.",
        "Schema source: supabase/migrations/ plus the hosted",
        "project. This PDF is generated, never hand-edited.",
    ]
    for i, note in enumerate(notes):
        canvas.text(notes_x, notes_y + 16 + i * 11.2, note, 7.2, False, INK)

    # Verified counts, read in the same session as the columns and keys.
    facts = schema.get("facts") or []
    if facts:
        facts_y = 400.0
        canvas.text(MARGIN, facts_y, "SCHEMA FACTS", 7.6, True, MUTED)
        canvas.text(
            MARGIN,
            facts_y + 14,
            "Read from the same catalog query as the diagram on %s."
            % schema["capturedOn"],
            7.2,
            False,
            MUTED,
        )
        for i, (label, value) in enumerate(facts):
            row_y = facts_y + 32 + i * 12.4
            canvas.text(MARGIN, row_y, label, 8.0, False, INK)
            canvas.text(MARGIN + 300, row_y, value, 8.0, True, INK)

    canvas.text(
        MARGIN,
        PAGE_H - 22,
        "DEMONSTRATION ONLY - no real fares, payments or availability. Generated by "
        "scripts/generate_erd.py from the live catalog. Page %d of %d."
        % (2, page_count),
        6.8,
        False,
        MUTED,
    )
    return canvas


# --------------------------------------------------------------------------
# PDF container
# --------------------------------------------------------------------------


def write_pdf(path, pages):
    objects = []  # list of bytes bodies, 1-based

    def add(body):
        objects.append(body)
        return len(objects)

    catalog_id = add(b"")  # placeholder, filled later
    pages_id = add(b"")
    font_regular = add(
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica "
        b"/Encoding /WinAnsiEncoding >>"
    )
    font_bold = add(
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold "
        b"/Encoding /WinAnsiEncoding >>"
    )

    kids = []
    for canvas in pages:
        stream = canvas_to_pdf_stream(canvas).encode("latin-1", "replace")
        content_id = add(
            b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"
        )
        page_id = add(
            (
                "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %s %s] "
                "/Resources << /Font << /F1 %d 0 R /F2 %d 0 R >> >> /Contents %d 0 R >>"
                % (
                    pages_id,
                    fmt(PAGE_W),
                    fmt(PAGE_H),
                    font_regular,
                    font_bold,
                    content_id,
                )
            ).encode("ascii")
        )
        kids.append(page_id)

    objects[catalog_id - 1] = b"<< /Type /Catalog /Pages %d 0 R >>" % pages_id
    objects[pages_id - 1] = (
        "<< /Type /Pages /Kids [%s] /Count %d >>"
        % (" ".join("%d 0 R" % k for k in kids), len(kids))
    ).encode("ascii")

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for index, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % index + body + b"\nendobj\n"
    xref_at = len(out)
    out += b"xref\n0 %d\n" % (len(objects) + 1)
    out += b"0000000000 65535 f \n"
    for offset in offsets[1:]:
        out += b"%010d 00000 n \n" % offset
    out += (
        b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n"
        % (len(objects) + 1, catalog_id, xref_at)
    )

    with open(path, "wb") as handle:
        handle.write(bytes(out))
    return len(out)


# --------------------------------------------------------------------------
# In-app layout asset
# --------------------------------------------------------------------------


def write_layout(path, schema, boxes, edges):
    payload = {
        "capturedOn": schema["capturedOn"],
        "source": "hosted Supabase project %s, schema public"
        % schema["supabaseProject"],
        "width": round(PAGE_W, 2),
        "height": round(PAGE_H, 2),
        "groups": schema["groups"],
        "tableCount": sum(1 for r in schema["relations"] if r["kind"] == "table"),
        "viewCount": sum(1 for r in schema["relations"] if r["kind"] == "view"),
        "foreignKeyCount": len(schema["foreignKeys"]),
        "boxes": [
            {
                "name": b["name"],
                "kind": b["kind"],
                "group": b["group"],
                "x": round(b["x"], 2),
                "y": round(b["y"], 2),
                "w": round(b["w"], 2),
                "h": round(b["h"], 2),
                "titleBar": TITLE_BAR,
                "rows": [
                    {
                        "name": r["name"],
                        "type": r["type"],
                        "pk": r["pk"],
                        "uq": r["uq"],
                        "note": bool(r.get("note")),
                        "y": round(r["y"], 2),
                    }
                    for r in b["rows"]
                ],
            }
            for b in boxes
        ],
        "edges": edges,
    }
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(payload, handle, indent=1, ensure_ascii=True)
        handle.write("\n")
    return len(json.dumps(payload))


def main():
    with open(SCHEMA, "r", encoding="utf-8") as handle:
        schema = json.load(handle)

    boxes, edges = build_layout(schema)
    named = {b["name"] for b in boxes}
    missing = [
        (c, p) for c, _, p, _ in schema["foreignKeys"] if c not in named or p not in named
    ]
    if missing:
        raise SystemExit("foreign keys point at relations that are not drawn: %s" % missing)

    pages = [draw_page_one(schema, boxes, edges, 2), draw_page_two(schema, boxes, 2)]
    size = write_pdf(OUT_PDF, pages)

    with open(OUT_SVG, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(canvas_to_svg(pages[0], PAGE_W, PAGE_H))
        handle.write("\n")

    layout_bytes = write_layout(OUT_LAYOUT, schema, boxes, edges)

    print("schema: %d relations, %d foreign keys" % (len(boxes), len(edges)))
    print("wrote %s (%d bytes, %d pages)" % (os.path.relpath(OUT_PDF, ROOT), size, len(pages)))
    print("wrote %s" % os.path.relpath(OUT_SVG, ROOT))
    print("wrote %s (%d bytes)" % (os.path.relpath(OUT_LAYOUT, ROOT), layout_bytes))


if __name__ == "__main__":
    main()
