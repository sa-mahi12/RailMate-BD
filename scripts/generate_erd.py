#!/usr/bin/env python3
"""Draw the RailMate BD entity-relationship diagram.

Input:  docs/architecture/schema.json  (the live `public` schema, transcribed
        from pg_catalog on the hosted project; see the file's own "note").
Output: docs/architecture/erd.pdf      vector PDF, A2 landscape:
                                        1     schema map - one card per area
                                        2-6   one detail page per area
                                        7     every foreign key + schema facts
        docs/architecture/erd.svg      page 1 as standalone SVG
        assets/data/erd-layout.json    the same pages as drawing ops, so the
                                       in-app viewer replays exactly the PDF

Standard library only, no network. Run from the repo root:

    python scripts/generate_erd.py

Design notes
------------
* Page 1 answers "what is in this database and how do the areas relate?" with
  six cards and five labelled arrows. Drawing all 45 foreign keys on one page
  turns into a spiderweb, so the lines live on the detail pages instead.
* Detail pages draw one area large: every column, and every foreign key inside
  the area as an orthogonal connector routed through the gutter between the two
  columns. References that leave the page are printed at the bottom.
* The PDF is written by hand (Helvetica base-14 fonts, uncompressed content
  streams) so the artifact is reproducible from source with no third-party
  toolchain. Regenerate whenever the schema changes.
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
MARGIN = 46.0
FOOTER_BASELINE = PAGE_H - 24.0
HEADER_RULE = 88.0
CONTENT_TOP = 118.0
CONTENT_BOTTOM = PAGE_H - 52.0

INK = (0.10, 0.16, 0.20)
MUTED = (0.42, 0.50, 0.54)
FAINT = (0.62, 0.68, 0.71)
LINE = (0.38, 0.46, 0.50)
PAPER = (1.0, 1.0, 1.0)
ROW_TINT = (0.965, 0.975, 0.980)

GROUP_COLORS = {
    "external": (0.62, 0.15, 0.18),
    "identity": (0.05, 0.35, 0.40),
    "rail": (0.10, 0.55, 0.36),
    "board": (0.16, 0.38, 0.72),
    "moderation": (0.80, 0.42, 0.10),
    "verification": (0.48, 0.28, 0.66),
    "views": (0.42, 0.44, 0.48),
}

SHORT_AREA = {
    "external": "Auth",
    "identity": "Accounts",
    "rail": "Rail",
    "board": "Board",
    "moderation": "Moderation",
    "verification": "Verification",
    "views": "Views",
}

DETAIL_PAGES = [
    ["identity"],
    ["rail"],
    ["board"],
    ["moderation"],
    ["verification", "views"],
]


def tint(color, amount):
    return tuple(c + (1.0 - c) * amount for c in color)


def fmt(n):
    return ("%.2f" % n).rstrip("0").rstrip(".") or "0"


def hexcolor(color):
    return "#%02x%02x%02x" % tuple(max(0, min(255, int(round(c * 255)))) for c in color)


# --------------------------------------------------------------------------
# Text measurement (approximate Helvetica; only used to avoid overflow)
# --------------------------------------------------------------------------

_NARROW = set("iljftrI.,:;'|!()[]/\\-")
_WIDE = set("mwMW@")
_UPPER = set("ABCDEFGHJKLNOPQRSTUVXYZ&")


def text_width(s, size, bold=False):
    total = 0.0
    for ch in s:
        if ch == " ":
            total += 0.28
        elif ch in _NARROW:
            total += 0.30
        elif ch in _WIDE:
            total += 0.86
        elif ch in _UPPER:
            total += 0.67
        elif ch.isdigit():
            total += 0.556
        else:
            total += 0.50
    return total * size * (1.03 if bold else 1.0)


def fit_text(s, size, width, bold=False, floor=6.0):
    """Shrink, then truncate, so a label never runs out of its box."""
    if text_width(s, size, bold) <= width:
        return s, size
    size = max(floor, floor + (size - floor) * width / max(1e-6, text_width(s, size, bold)))
    while len(s) > 4 and text_width(s, size, bold) > width:
        s = s[:-1]
    if s != s or text_width(s, size, bold) > width:
        s = s[:4]
    return s, size


# --------------------------------------------------------------------------
# Canvas: one list of ops, serialised to PDF, SVG and JSON
# --------------------------------------------------------------------------


class Canvas:
    def __init__(self):
        self.ops = []

    def rect(self, x, y, w, h, fill=None, stroke=None, lw=0.7, dash=None, radius=0.0):
        self.ops.append(("rect", x, y, w, h, fill, stroke, lw, dash, radius))

    def line(self, x1, y1, x2, y2, color, lw=0.55, dash=None):
        self.ops.append(("line", x1, y1, x2, y2, color, lw, dash))

    def path(self, points, color, lw=0.7, dash=None, arrow=True, size=6.0):
        for i in range(len(points) - 1):
            self.line(
                points[i][0],
                points[i][1],
                points[i + 1][0],
                points[i + 1][1],
                color,
                lw,
                dash,
            )
        if arrow and len(points) >= 2:
            self.arrow_head(
                points[-2][0], points[-2][1], points[-1][0], points[-1][1], color, size
            )

    def arrow_head(self, x1, y1, x2, y2, color, size=6.0):
        angle = math.atan2(y2 - y1, x2 - x1)
        for delta in (math.radians(150), math.radians(-150)):
            self.line(
                x2,
                y2,
                x2 + size * math.cos(angle + delta),
                y2 + size * math.sin(angle + delta),
                color,
                0.8,
            )

    def text(self, x, y, s, size=7.0, bold=False, color=INK, width=None):
        if width is not None:
            s, size = fit_text(s, size, width, bold)
        self.ops.append(("text", x, y, s, size, bold, color))

    def text_right(self, x_right, y, s, size=7.0, bold=False, color=INK, width=None):
        self.text(x_right - text_width(s, size, bold), y, s, size, bold, color, width)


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


def rounded_rect_path(x, y, w, h, r, to_pdf_y):
    """A rounded rectangle as one PDF path: four straight sides joined by four
    cubic corners. `to_pdf_y` flips the canvas y-down axis into PDF's y-up one."""
    r = min(r, w / 2, h / 2)
    if r <= 0.01:
        return ["%s %s %s %s re" % (fmt(x), fmt(to_pdf_y(y, h)), fmt(w), fmt(h))]
    k = 0.5523 * r

    def pt(px, py):
        return "%s %s" % (fmt(px), fmt(to_pdf_y(py, 0)))

    def curve(p1, p2, p3):
        return "%s %s %s c" % (pt(*p1), pt(*p2), pt(*p3))

    return [
        "%s m" % pt(x + r, y),
        "%s l" % pt(x + w - r, y),
        curve((x + w - r + k, y), (x + w, y + r - k), (x + w, y + r)),
        "%s l" % pt(x + w, y + h - r),
        curve((x + w, y + h - r + k), (x + w - r + k, y + h), (x + w - r, y + h)),
        "%s l" % pt(x + r, y + h),
        curve((x + r - k, y + h), (x, y + h - r + k), (x, y + h - r)),
        "%s l" % pt(x, y + r),
        curve((x, y + r - k), (x + r - k, y), (x + r, y)),
        "h",
    ]


def canvas_to_pdf_stream(canvas):
    parts = []

    def flip(y, h=0.0):
        return PAGE_H - y - h

    for op in canvas.ops:
        kind = op[0]
        if kind == "rect":
            _, x, y, w, h, fill, stroke, lw, dash, radius = op
            parts.append("q")
            if dash:
                parts.append("[%s] 0 d" % " ".join(fmt(v) for v in dash))
            if fill:
                parts.append("%s %s %s rg" % tuple(fmt(v) for v in fill))
            if stroke:
                parts.append("%s %s %s RG" % tuple(fmt(v) for v in stroke))
                parts.append("%s w" % fmt(lw))
            parts.extend(rounded_rect_path(x, y, w, h, radius, flip))
            if fill and stroke:
                parts.append("B")
            elif fill:
                parts.append("f")
            else:
                parts.append("S")
            parts.append("Q")
        elif kind == "line":
            _, x1, y1, x2, y2, color, lw, dash = op
            parts.append("q")
            parts.append("%s %s %s RG" % tuple(fmt(v) for v in color))
            parts.append("%s w 1 J" % fmt(lw))
            if dash:
                parts.append("[%s] 0 d" % " ".join(fmt(v) for v in dash))
            parts.append(
                "%s %s m %s %s l S"
                % (fmt(x1), fmt(flip(y1)), fmt(x2), fmt(flip(y2)))
            )
            parts.append("Q")
        elif kind == "text":
            _, x, y, s, size, bold, color = op
            font = "F2" if bold else "F1"
            parts.append("BT")
            parts.append("/%s %s Tf" % (font, fmt(size)))
            parts.append("%s %s %s rg" % tuple(fmt(v) for v in color))
            parts.append("1 0 0 1 %s %s Tm" % (fmt(x), fmt(flip(y))))
            parts.append("(%s) Tj" % pdf_escape(s))
            parts.append("ET")
    return "\n".join(parts)


def svg_escape(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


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
        kind = op[0]
        if kind == "rect":
            _, x, y, w, h, fill, stroke, lw, dash, radius = op
            attrs = [
                'x="%s" y="%s" width="%s" height="%s"'
                % (fmt(x), fmt(y), fmt(w), fmt(h)),
                'fill="%s"' % ("none" if not fill else hexcolor(fill)),
            ]
            if radius:
                attrs.append('rx="%s"' % fmt(radius))
            if stroke:
                attrs.append(
                    'stroke="%s" stroke-width="%s"' % (hexcolor(stroke), fmt(lw))
                )
            if dash:
                attrs.append('stroke-dasharray="%s"' % " ".join(fmt(v) for v in dash))
            out.append("<rect %s/>" % " ".join(attrs))
        elif kind == "line":
            _, x1, y1, x2, y2, color, lw, dash = op
            attrs = [
                'x1="%s" y1="%s" x2="%s" y2="%s"'
                % (fmt(x1), fmt(y1), fmt(x2), fmt(y2)),
                'stroke="%s" stroke-width="%s"' % (hexcolor(color), fmt(lw)),
                'stroke-linecap="round"',
            ]
            if dash:
                attrs.append('stroke-dasharray="%s"' % " ".join(fmt(v) for v in dash))
            out.append("<line %s/>" % " ".join(attrs))
        elif kind == "text":
            _, x, y, s, size, bold, color = op
            out.append(
                '<text x="%s" y="%s" font-size="%s" fill="%s"%s>%s</text>'
                % (
                    fmt(x),
                    fmt(y),
                    fmt(size),
                    hexcolor(color),
                    ' font-weight="bold"' if bold else "",
                    svg_escape(s),
                )
            )
    out.append("</svg>")
    return "\n".join(out)


def canvas_to_ops(canvas):
    """Compact drawing ops for the in-app viewer. Colours become hex strings."""
    ops = []
    for op in canvas.ops:
        kind = op[0]
        if kind == "rect":
            _, x, y, w, h, fill, stroke, lw, dash, radius = op
            ops.append(
                [
                    "r",
                    round(x, 2),
                    round(y, 2),
                    round(w, 2),
                    round(h, 2),
                    hexcolor(fill) if fill else None,
                    hexcolor(stroke) if stroke else None,
                    round(lw, 2),
                    [round(v, 2) for v in dash] if dash else None,
                    round(radius, 2),
                ]
            )
        elif kind == "line":
            _, x1, y1, x2, y2, color, lw, dash = op
            ops.append(
                [
                    "l",
                    round(x1, 2),
                    round(y1, 2),
                    round(x2, 2),
                    round(y2, 2),
                    hexcolor(color),
                    round(lw, 2),
                    [round(v, 2) for v in dash] if dash else None,
                ]
            )
        elif kind == "text":
            _, x, y, s, size, bold, color = op
            ops.append(
                ["t", round(x, 2), round(y, 2), s, round(size, 2), bold, hexcolor(color)]
            )
    return ops


# --------------------------------------------------------------------------
# Schema model
# --------------------------------------------------------------------------


def parse_column(line):
    parts = line.split()
    name = parts[0]
    ctype = parts[1] if len(parts) > 1 else ""
    flags = set(parts[2:])
    return {"name": name, "type": ctype, "pk": "pk" in flags, "uq": "uq" in flags}


class Relation:
    def __init__(self, raw, index):
        self.index = index
        self.name = raw["name"]
        self.kind = raw["kind"]
        self.group = raw["group"]
        self.columns = [parse_column(c) for c in raw["columns"]]
        note = (raw.get("note") or "").strip()
        self.note = note
        if note:
            self.columns.append(
                {"name": note, "type": "", "pk": False, "uq": False, "note": True}
            )
        self.refs_out = []

    @property
    def is_container(self):
        return self.kind in ("view", "external")

    @property
    def row_count(self):
        return len([c for c in self.columns if not c.get("note")])


class Model:
    def __init__(self, schema):
        self.schema = schema
        self.relations = [Relation(r, i) for i, r in enumerate(schema["relations"])]
        self.by_name = {r.name: r for r in self.relations}
        self.groups = schema["groups"]
        self.order = [g for g in self.groups if any(r.group == g for r in self.relations)]
        self.fks = [
            {
                "child": c_t,
                "child_col": c_c,
                "parent": p_t,
                "parent_col": p_c,
                "child_group": self.by_name[c_t].group,
                "parent_group": self.by_name[p_t].group,
            }
            for c_t, c_c, p_t, p_c in schema["foreignKeys"]
        ]
        for fk in self.fks:
            fk["intra"] = fk["child_group"] == fk["parent_group"]
        for rel in self.relations:
            seen = []
            for fk in self.fks:
                if fk["child"] != rel.name or fk["intra"]:
                    continue
                if fk["parent"] not in seen:
                    seen.append(fk["parent"])
            rel.refs_out = seen

    def of_group(self, group):
        return [r for r in self.relations if r.group == group]

    def intra_edges(self, group):
        return [fk for fk in self.fks if fk["intra"] and fk["child_group"] == group]

    def cross_edges(self, group):
        return [fk for fk in self.fks if not fk["intra"] and fk["child_group"] == group]

    def area_counts(self):
        counts = {}
        for fk in self.fks:
            if fk["intra"]:
                continue
            key = (fk["child_group"], fk["parent_group"])
            counts[key] = counts.get(key, 0) + 1
        return counts


# --------------------------------------------------------------------------
# Relation box
# --------------------------------------------------------------------------

NAME_RATIO = 0.46


def box_metrics(step):
    """One ladder drives the whole page: row height plus proportional type."""
    row_h = step
    return {
        "row_h": row_h,
        "row": row_h * 0.60,
        "title_h": row_h * 1.85,
        "title": row_h * 0.78,
        "pad": row_h * 0.55,
        "tag_pad": row_h * 2.6,
        "note_h": row_h * 1.15,
    }


def box_height(rel, m):
    return m["title_h"] + len(rel.columns) * m["row_h"] + m["pad"]


def box_geometry(rel, x, y, w, m):
    h = box_height(rel, m)
    row_y = [
        y + m["title_h"] + m["row_h"] * (i + 1) - m["row_h"] * 0.30
        for i in range(len(rel.columns))
    ]
    return {"x": x, "y": y, "w": w, "h": h, "rowY": row_y}


def draw_box(canvas, rel, geo, m):
    x, y, w, h = geo["x"], geo["y"], geo["w"], geo["h"]
    color = GROUP_COLORS[rel.group]
    dashed = (3.2, 2.4) if rel.is_container else None
    radius = max(2.5, m["row_h"] * 0.32)

    canvas.rect(x, y, w, h, PAPER, color, 1.0, dashed, radius)
    canvas.rect(x, y, w, m["title_h"], tint(color, 0.88), None, 0, None, radius)
    # Square off the bottom corners of the title strip.
    canvas.rect(x, y + m["title_h"] - radius, w, radius, tint(color, 0.88), None, 0)
    canvas.line(x, y + m["title_h"], x + w, y + m["title_h"], tint(color, 0.35), 0.9)

    suffix = ""
    if rel.kind == "view":
        suffix = "  view"
    elif rel.kind == "external":
        suffix = "  external"
    canvas.text(
        x + 6,
        y + m["title_h"] * 0.68,
        rel.name + suffix,
        m["title"] + (0.6 if rel.is_container else 0) + (0.4 if m["row_h"] >= 16 else 0),
        True,
        color,
        width=w - 12,
    )

    type_x = x + w * NAME_RATIO
    tag_x = x + w - m["tag_pad"]
    for i, column in enumerate(rel.columns):
        row_y = geo["rowY"][i]
        if i % 2 == 1:
            canvas.rect(x + 1, row_y - m["row_h"] * 0.72, w - 2, m["row_h"], ROW_TINT)
        if column.get("note"):
            canvas.text(
                x + 6,
                row_y,
                column["name"],
                m["row"] - 1.0,
                False,
                MUTED,
                width=w - 12,
            )
            continue
        name_width = type_x - x - 10
        canvas.text(
            x + 6,
            row_y,
            column["name"],
            m["row"],
            column["pk"],
            INK,
            width=name_width,
        )
        canvas.text(
            type_x,
            row_y,
            column["type"],
            m["row"],
            False,
            MUTED,
            width=tag_x - type_x - 4,
        )
        if column["pk"]:
            canvas.text_right(tag_x + m["tag_pad"] - 6, row_y, "PK", m["row"] - 0.8, True, color)
        elif column["uq"]:
            canvas.text_right(tag_x + m["tag_pad"] - 6, row_y, "UQ", m["row"] - 0.8, False, MUTED)


# --------------------------------------------------------------------------
# Page chrome
# --------------------------------------------------------------------------


def draw_chrome(canvas, page_no, page_count, title, subtitle):
    canvas.text(MARGIN, 54, title, 19.0, True, INK, width=PAGE_W - 2 * MARGIN - 250)
    canvas.text(MARGIN, 76, subtitle, 9.2, False, MUTED, width=PAGE_W - 2 * MARGIN - 120)
    canvas.line(MARGIN, HEADER_RULE, PAGE_W - MARGIN, HEADER_RULE, FAINT, 0.9)
    canvas.text_right(
        PAGE_W - MARGIN,
        54,
        "RAILMATE BD  /  ERD",
        8.4,
        True,
        MUTED,
    )
    canvas.text(
        MARGIN,
        FOOTER_BASELINE,
        "DEMONSTRATION ONLY - no real fares, payments or availability. Generated by "
        "scripts/generate_erd.py from the hosted catalog; edit the script, not this PDF.",
        7.0,
        False,
        MUTED,
    )
    canvas.text_right(
        PAGE_W - MARGIN,
        FOOTER_BASELINE,
        "Page %d of %d" % (page_no, page_count),
        7.0,
        False,
        MUTED,
    )


# --------------------------------------------------------------------------
# Page 1: schema map
# --------------------------------------------------------------------------

MAP_ROW_H = 31.0
MAP_HEADER_H = 42.0
MAP_PAD = 14.0


def map_card_height(count, cols, note_lines=0):
    rows = math.ceil(count / cols)
    return (
        MAP_HEADER_H
        + MAP_PAD
        + rows * MAP_ROW_H
        + MAP_PAD
        + (note_lines * (MAP_ROW_H * 0.62))
    )


def draw_map_card(canvas, model, group, x, y, w, h, note=None):
    color = GROUP_COLORS[group]
    relations = model.of_group(group)
    cols = 2 if len(relations) > 4 else 1
    canvas.rect(x, y, w, h, tint(color, 0.965), tint(color, 0.55), 1.0, None, 8)
    canvas.rect(x, y, w, MAP_HEADER_H, tint(color, 0.86), None, 0, None, 8)
    canvas.rect(x, y + MAP_HEADER_H - 8, w, 8, tint(color, 0.86), None, 0)
    canvas.text(x + 12, y + 27, model.groups[group].upper(), 10.4, True, tint(color, 0.02))
    canvas.text_right(
        x + w - 12,
        y + 27,
        "%d" % len(relations),
        10.4,
        True,
        tint(color, 0.30),
    )

    inner_w = (w - 2 * MAP_PAD) / cols
    for i, rel in enumerate(relations):
        col = i % cols
        row = i // cols
        rx = x + MAP_PAD + col * inner_w
        ry = y + MAP_HEADER_H + MAP_PAD + row * MAP_ROW_H + MAP_ROW_H * 0.68
        canvas.text(
            rx,
            ry,
            rel.name,
            9.4,
            rel.kind == "table",
            INK,
            width=inner_w - 74,
        )
        canvas.text(
            rx + inner_w - 68,
            ry,
            "%d cols" % rel.row_count,
            8.2,
            False,
            MUTED,
        )
        if rel.kind != "table":
            canvas.text(
                rx + inner_w - 18,
                ry,
                "v",
                8.2,
                True,
                GROUP_COLORS["views"],
            )
    if note:
        canvas.text(
            x + MAP_PAD,
            y + h - MAP_PAD + 2,
            note,
            8.2,
            False,
            MUTED,
            width=w - 2 * MAP_PAD,
        )


def build_map(model, page_no, page_total):
    canvas = Canvas()
    counts = model.area_counts()

    def to_core(group):
        return sum(v for (c, p), v in counts.items() if c == group and p in ("identity", "external"))

    # Core card: identity + external in one panel, drawn as two sections.
    core_x, core_w = 618.0, 470.0
    core_y, core_h = 232.0, 402.0
    draw_core_card(canvas, model, core_x, core_y, core_w, core_h)

    # Left column.
    rail_y = 232.0
    rail_h = map_card_height(6, 2)
    draw_map_card(canvas, model, "rail", MARGIN, rail_y, 500, rail_h)

    # Right column.
    board_y = 172.0
    board_h = map_card_height(7, 2)
    draw_map_card(canvas, model, "board", 1138, board_y, 500, board_h)

    mod_y = board_y + board_h + 34
    mod_h = map_card_height(7, 2)
    draw_map_card(canvas, model, "moderation", 1138, mod_y, 500, mod_h)

    ver_y = mod_y + mod_h + 34
    ver_h = map_card_height(2, 1)
    draw_map_card(canvas, model, "verification", 1138, ver_y, 500, ver_h)

    views_y = ver_y + ver_h + 30
    views_h = map_card_height(2, 1, note_lines=1)
    draw_map_card(
        canvas,
        model,
        "views",
        1138,
        views_y,
        500,
        views_h,
        note="read-only; no foreign keys of their own",
    )

    # Arrows, one per area, labelled with how many keys reach the core.
    arrow(canvas, [(MARGIN + 500, rail_y + 46), (core_x, rail_y + 46)],
          "%d FK" % to_core("rail"), color=GROUP_COLORS["rail"], label_above=True)
    arrow(canvas, [(1138, core_y + 40), (core_x + core_w, core_y + 40)],
          "%d FK" % to_core("board"), color=GROUP_COLORS["board"], label_above=True)
    arrow(canvas, [(1138, mod_y + 40), (core_x + core_w, mod_y + 40)],
          "%d FK" % to_core("moderation"), color=GROUP_COLORS["moderation"], label_above=True)
    arrow(
        canvas,
        [(1138, ver_y + 36), (1046, ver_y + 36), (1046, core_y + core_h)],
        "%d FK" % to_core("verification"),
        color=GROUP_COLORS["verification"],
        label_xy=(1054, ver_y + 30),
    )
    arrow(
        canvas,
        [(1360, mod_y), (1360, board_y + board_h)],
        "1 FK",
        color=GROUP_COLORS["moderation"],
        label_xy=(1370, (mod_y + board_y + board_h) / 2 + 4),
    )

    # Where every cross-area key goes.
    table_x, table_y, table_w = MARGIN, 430.0, 500.0
    canvas.text(table_x, table_y, "WHERE THE AREAS REFER TO EACH OTHER", 9.0, True, MUTED)
    canvas.line(table_x, table_y + 9, table_x + table_w, table_y + 9, FAINT, 0.8)
    pairs = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))
    row_y = table_y + 32
    for (child, parent), value in pairs:
        canvas.text(table_x, row_y, SHORT_AREA[child], 9.4, True, GROUP_COLORS[child])
        canvas.text(table_x + 150, row_y, "->", 9.4, False, MUTED)
        canvas.text(table_x + 186, row_y, SHORT_AREA[parent], 9.4, True, GROUP_COLORS[parent])
        canvas.text_right(
            table_x + table_w, row_y, "%d" % value, 9.4, True, INK
        )
        canvas.line(table_x, row_y + 7, table_x + table_w, row_y + 7, ROW_TINT, 0.6)
        row_y += 23
    canvas.text(
        table_x,
        row_y + 12,
        "Each row counts foreign keys that leave one area and point at a row in another.",
        8.2,
        False,
        MUTED,
        width=table_w,
    )

    # Reading guide, filling the space under the table.
    guide_y = 700.0
    canvas.text(table_x, guide_y, "HOW TO READ THIS DIAGRAM", 9.0, True, MUTED)
    canvas.line(table_x, guide_y + 9, table_x + table_w, guide_y + 9, FAINT, 0.8)
    reading = [
        "A coloured card is one area of the schema. It lists that area's tables and",
        "how many columns each one has; the number at the right is the table count.",
        "An arrow counts the foreign keys that leave an area for accounts or auth.",
        "The table above lists all eight area-to-area pairs in full.",
        "Solid boxes are tables. Dashed boxes are the two read-only views and the",
        "external auth table. PK and UQ mark primary and single-column unique keys.",
    ]
    for i, line in enumerate(reading):
        canvas.text(table_x, guide_y + 30 + i * 17.0, line, 9.0, False, INK, width=table_w)

    # Facts strip along the bottom. It starts below the lowest card, so the
    # divider cannot be drawn through the views card when its note wraps.
    facts = model.schema.get("facts") or []
    facts_y = max(948.0, views_y + views_h + 24)
    canvas.line(MARGIN, facts_y - 16, PAGE_W - MARGIN, facts_y - 16, FAINT, 0.9)
    canvas.text(MARGIN, facts_y + 2, "AT A GLANCE", 9.0, True, MUTED)
    per_row = 4
    col_w = (PAGE_W - 2 * MARGIN) / per_row
    for i, (label, value) in enumerate(facts):
        fx = MARGIN + (i % per_row) * col_w
        fy = facts_y + 30 + (i // per_row) * 56
        canvas.text(fx, fy, value, 20.0, True, INK, width=col_w - 16)
        canvas.text(fx, fy + 17, label, 8.6, False, MUTED, width=col_w - 16)

    # How to read the rest.
    canvas.text(MARGIN, facts_y + 138, "THE PAGES THAT FOLLOW", 9.0, True, MUTED)
    guide = (
        "2 Accounts and staff roles  |  3 Stations, trips and bookings  |  "
        "4 Journey Board  |  5 Moderation  |  6 Verification and views  |  "
        "7 every foreign key and the schema facts"
    )
    canvas.text(MARGIN, facts_y + 156, guide, 9.0, False, INK, width=PAGE_W - 2 * MARGIN)

    draw_chrome(
        canvas,
        page_no,
        page_total,
        "RailMate BD - entity-relationship diagram",
        "Schema map: what the database holds, grouped by area. Arrows are the foreign "
        "keys that reach accounts or auth; the table below lists every pair. Detail "
        "pages 2-6 draw each area's tables and the keys between them.",
    )
    page = {
        "id": "map",
        "title": "Schema map",
        "subtitle": "What the database holds, grouped by area.",
        "kind": "map",
        "ops": canvas_to_ops(canvas),
    }
    return page


def draw_core_card(canvas, model, x, y, w, h):
    color = GROUP_COLORS["identity"]
    canvas.rect(x, y, w, h, tint(color, 0.965), tint(color, 0.45), 1.2, None, 10)
    canvas.rect(x, y, w, MAP_HEADER_H, tint(color, 0.84), None, 0, None, 10)
    canvas.rect(x, y + MAP_HEADER_H - 8, w, 8, tint(color, 0.84), None, 0)
    canvas.text(x + 14, y + 27, "ACCOUNTS AND AUTH", 11.0, True, tint(color, 0.02))
    canvas.text_right(x + w - 14, y + 27, "CORE", 9.0, True, tint(color, 0.35))

    cursor = y + MAP_HEADER_H + 16
    canvas.text(x + 14, cursor, "public schema - signed-in identities and staff", 8.6, False, MUTED)
    cursor += 10
    for rel in model.of_group("identity"):
        cursor += MAP_ROW_H
        canvas.text(x + 14, cursor - 8, rel.name, 9.8, True, INK)
        canvas.text_right(x + w - 14, cursor - 8, "%d cols" % rel.row_count, 8.2, False, MUTED)

    cursor += MAP_ROW_H * 0.9
    canvas.line(x + 14, cursor, x + w - 14, cursor, tint(color, 0.55), 0.9)
    cursor += 20
    ext_color = GROUP_COLORS["external"]
    canvas.text(x + 14, cursor, "AUTH SCHEMA - NOT OWNED BY THIS APP", 8.6, True, ext_color)
    cursor += 6
    for rel in model.of_group("external"):
        cursor += MAP_ROW_H
        canvas.text(x + 14, cursor - 8, rel.name, 9.8, True, ext_color)
        canvas.text_right(
            x + w - 14, cursor - 8, "%d col" % rel.row_count, 8.2, False, MUTED
        )
    cursor += 20
    canvas.text(
        x + 14,
        cursor,
        "Every profile id is an auth user id. The app never writes here.",
        8.4,
        False,
        MUTED,
        width=w - 28,
    )
    cursor += 22
    ending_here = sum(
        1 for fk in model.fks if fk["parent_group"] in ("identity", "external")
    )
    canvas.text(
        x + 14,
        cursor,
        "%d of the %d foreign keys end in this panel; the rest are inside an "
        "area, or listed at the foot of the detail page they cross."
        % (ending_here, len(model.fks)),
        8.4,
        False,
        MUTED,
        width=w - 28,
    )


def arrow(canvas, points, label, color, label_above=False, label_xy=None):
    canvas.path(points, LINE, 1.1, arrow=True, size=7.0)
    x1, y1 = points[0]
    x2, y2 = points[-1]
    if label_xy is not None:
        canvas.text(label_xy[0], label_xy[1], label, 9.0, True, color)
        return
    # Label at the midpoint of the first segment, on the side with room.
    mx = (x1 + x2) / 2
    my = (y1 + y2) / 2
    if abs(y2 - y1) < abs(x2 - x1):
        ly = my - 9 if label_above else my + 15
        canvas.text(mx - text_width(label, 9.0, True) / 2, ly, label, 9.0, True, color)
    else:
        canvas.text(mx + 9, my + 4, label, 9.0, True, color)


# --------------------------------------------------------------------------
# Detail pages
# --------------------------------------------------------------------------

DETAIL_LADDER = [32.0, 30.0, 28.0, 26.0, 24.0, 22.0, 20.0, 18.0, 16.0, 14.0, 13.0, 12.0, 11.0, 10.0]
COLUMN_GAP = 118.0
PANEL_GAP = 44.0
PANEL_HEADER = 34.0
BOX_GAP = 20.0


def route_edges(canvas, model, placements, m):
    """Orthogonal connectors routed through the gutter between the two columns.

    Every edge in one gutter gets its own vertical lane, so no two connectors
    share a line. A connector never crosses a table box: it leaves the box on
    the side that faces the gutter and runs vertically only inside the gutter.
    """
    geo_by_name = {rel.name: geo for rel, geo in placements}
    lanes = {}

    for fk in model.fks:
        if fk["child"] not in geo_by_name or fk["parent"] not in geo_by_name:
            continue
        if fk["child_group"] != fk["parent_group"]:
            continue
        cg = geo_by_name[fk["child"]]
        pg = geo_by_name[fk["parent"]]
        if cg["panel"] != pg["panel"]:
            continue
        ncols = cg.get("ncols", 1)
        same_column = cg["col"] == pg["col"]
        cy = column_y(model.by_name[fk["child"]], fk["child_col"], cg)
        py = column_y(model.by_name[fk["parent"]], fk["parent_col"], pg)

        if not same_column:
            left = min(cg["col"], pg["col"])
            left_geo = cg if cg["col"] == left else pg
            gutter_left = left_geo["x"] + left_geo["w"]
            key = (cg["panel"], left)
            start, end = (
                ((cg["x"] + cg["w"], cy), (pg["x"], py))
                if cg["col"] < pg["col"]
                else ((cg["x"], cy), (pg["x"] + pg["w"], py))
            )
        else:
            # Same column: leave and re-enter on the side that faces a gutter.
            if cg["col"] == 0 and ncols > 1:
                gutter_left = cg["x"] + cg["w"]
                key = (cg["panel"], 0)
                start, end = (cg["x"] + cg["w"], cy), (pg["x"] + pg["w"], py)
            elif cg["col"] > 0:
                gutter_left = cg["x"] - COLUMN_GAP
                key = (cg["panel"], cg["col"] - 1)
                start, end = (cg["x"], cy), (pg["x"], py)
            else:
                gutter_left = cg["x"] + cg["w"]
                key = (cg["panel"], 0, "single")
                start, end = (cg["x"] + cg["w"], cy), (pg["x"] + pg["w"], py)

        lane = lanes.get(key, 0)
        lanes[key] = lane + 1
        gx = gutter_left + 20 + (lane % 6) * 14
        gx = min(gx, gutter_left + COLUMN_GAP - 12)
        # Several keys usually land on the same `id` row; nudge the entry point
        # so the arrow heads stay individually visible.
        py = py + ((lane % 3) - 1) * 3.5

        canvas.path([start, (gx, cy), (gx, py), (end[0], py)], LINE, 1.05, arrow=True, size=6.5)


def column_y(rel, column_name, geo):
    for i, column in enumerate(rel.columns):
        if column["name"] == column_name:
            return geo["rowY"][i]
    return geo["y"] + geo["h"] / 2


def build_detail(model, groups, page_no, page_total):
    cross = [fk for g in groups for fk in model.cross_edges(g)]
    cross_lines = [
        "%s.%s  ->  %s.%s" % (fk["child"], fk["child_col"], fk["parent"], fk["parent_col"])
        for fk in cross
    ]
    block_cols = 2 if len(cross_lines) > 8 else 1
    block_rows = math.ceil(len(cross_lines) / block_cols) if cross_lines else 0
    block_h = 26 + block_rows * 12.0 if cross_lines else 0
    limit = CONTENT_BOTTOM - block_h - (18 if cross_lines else 0)

    chosen = None
    for step in DETAIL_LADDER:
        m = box_metrics(step)
        placements, panel_w, bottom = layout_detail_fixed(model, groups, m)
        if bottom <= limit:
            chosen = (step, m, placements, panel_w, bottom)
            break
    if chosen is None:
        raise SystemExit("detail page %d does not fit even at the smallest step" % page_no)
    step, m, placements, panel_w, bottom = chosen

    canvas = Canvas()
    # Panel backgrounds, behind the boxes.
    for panel_index, group in enumerate(groups):
        color = GROUP_COLORS[group]
        px = MARGIN + panel_index * (panel_w + PANEL_GAP)
        panel_bottom = max(
            (geo["y"] + geo["h"] for rel, geo in placements if geo["panel"] == panel_index),
            default=CONTENT_TOP + 60,
        )
        canvas.rect(
            px,
            CONTENT_TOP,
            panel_w,
            panel_bottom - CONTENT_TOP + 18,
            tint(color, 0.972),
            tint(color, 0.62),
            0.9,
            None,
            8,
        )
        canvas.text(px + 12, CONTENT_TOP + 24, model.groups[group].upper(), 9.6, True, tint(color, 0.05))

    for rel, geo in placements:
        draw_box(canvas, rel, geo, m)

    route_edges(canvas, model, placements, m)

    if cross_lines:
        block_y = CONTENT_BOTTOM - block_h
        canvas.line(MARGIN, block_y - 12, PAGE_W - MARGIN, block_y - 12, FAINT, 0.9)
        canvas.text(
            MARGIN,
            block_y + 2,
            "REFERENCES THAT LEAVE THIS PAGE (%d)" % len(cross_lines),
            8.4,
            True,
            MUTED,
        )
        col_w = (PAGE_W - 2 * MARGIN) / block_cols
        for i, line in enumerate(cross_lines):
            col = i // block_rows
            row = i % block_rows
            canvas.text(
                MARGIN + col * col_w,
                block_y + 20 + row * 12.0,
                line,
                8.6,
                False,
                INK,
                width=col_w - 16,
            )

    title = " + ".join(model.groups[g] for g in groups)
    intra = sum(len(model.intra_edges(g)) for g in groups)
    tables = sum(1 for g in groups for r in model.of_group(g) if r.kind == "table")
    views = sum(1 for g in groups for r in model.of_group(g) if r.kind == "view")
    bits = ["%d tables" % tables]
    if views:
        bits.append("%d views" % views)
    bits.append("%d relationships inside" % intra)
    bits.append("%d leaving the page" % len(cross_lines))
    draw_chrome(
        canvas,
        page_no,
        page_total,
        title,
        "Detail page - every column, and the keys inside this area as connectors "
        "routed between the columns. " + ", ".join(bits) + ".",
    )

    page = {
        "id": "-".join(groups),
        "title": title,
        "subtitle": ", ".join(bits),
        "kind": "detail",
        "ops": canvas_to_ops(canvas),
    }
    return page


def layout_detail_fixed(model, groups, m):
    usable = PAGE_W - 2 * MARGIN
    panel_w = (usable - PANEL_GAP * (len(groups) - 1)) / len(groups)
    placements = []
    bottom = 0.0
    for panel_index, group in enumerate(groups):
        relations = model.of_group(group)
        ncols = 2 if len(relations) > 4 else 1
        gutter = COLUMN_GAP if ncols == 2 else 0.0
        box_w = (panel_w - gutter) / ncols
        panel_x = MARGIN + panel_index * (panel_w + PANEL_GAP)
        heights = [0.0] * ncols
        buckets = [[] for _ in range(ncols)]
        for rel in relations:
            target = heights.index(min(heights))
            buckets[target].append(rel)
            heights[target] += box_height(rel, m) + BOX_GAP
        for col, bucket in enumerate(buckets):
            y = CONTENT_TOP + 52
            bx = panel_x + col * (box_w + gutter)
            for rel in bucket:
                geo = box_geometry(rel, bx, y, box_w, m)
                geo["panel"] = panel_index
                geo["col"] = col
                geo["ncols"] = ncols
                placements.append((rel, geo))
                y = geo["y"] + geo["h"] + BOX_GAP
                bottom = max(bottom, geo["y"] + geo["h"])
    return placements, panel_w, bottom


# --------------------------------------------------------------------------
# Keys page
# --------------------------------------------------------------------------


def build_keys_page(model, page_no, page_total):
    canvas = Canvas()
    rows = [
        "%s.%s  ->  %s.%s"
        % (fk["child"], fk["child_col"], fk["parent"], fk["parent_col"])
        for fk in model.fks
    ]

    canvas.text(MARGIN, 140, "FOREIGN KEYS (%d)" % len(rows), 10.0, True, MUTED)
    canvas.line(MARGIN, 149, MARGIN + 1130, 149, FAINT, 0.8)
    cols = 3
    per_col = math.ceil(len(rows) / cols)
    col_w = 372.0
    for i, row in enumerate(rows):
        col = i // per_col
        line_no = i % per_col
        canvas.text(
            MARGIN + col * (col_w + 24),
            176 + line_no * 23.0,
            row,
            10.0,
            False,
            INK,
            width=col_w,
        )

    # Table inventory: every relation with its size and how connected it is.
    out_count = {}
    in_count = {}
    for fk in model.fks:
        out_count[fk["child"]] = out_count.get(fk["child"], 0) + 1
        in_count[fk["parent"]] = in_count.get(fk["parent"], 0) + 1
    inv_y = 176 + per_col * 23.0 + 50
    canvas.text(MARGIN, inv_y, "TABLE INVENTORY (%d)" % len(model.relations), 10.0, True, MUTED)
    canvas.line(MARGIN, inv_y + 9, MARGIN + 1130, inv_y + 9, FAINT, 0.8)
    inv_rows = model.relations
    inv_per_col = math.ceil(len(inv_rows) / 3)
    for i, rel in enumerate(inv_rows):
        col = i // inv_per_col
        line_no = i % inv_per_col
        text = "%s  -  %d cols, %d out, %d in" % (
            rel.name,
            rel.row_count,
            out_count.get(rel.name, 0),
            in_count.get(rel.name, 0),
        )
        canvas.text(
            MARGIN + col * (col_w + 24),
            inv_y + 30 + line_no * 21.0,
            text,
            9.6,
            rel.kind == "table",
            INK,
            width=col_w,
        )

    facts_x = PAGE_W - MARGIN - 330
    canvas.text(facts_x, 140, "SCHEMA FACTS", 10.0, True, MUTED)
    canvas.line(facts_x, 149, PAGE_W - MARGIN, 149, FAINT, 0.8)
    canvas.text(
        facts_x,
        172,
        "Read from the same catalog query as the diagram on %s." % model.schema["capturedOn"],
        8.8,
        False,
        MUTED,
        width=330,
    )
    for i, (label, value) in enumerate(model.schema.get("facts") or []):
        row_y = 200 + i * 26
        canvas.text(facts_x, row_y, label, 9.6, False, INK, width=250)
        canvas.text_right(facts_x + 330, row_y, value, 11.0, True, INK)

    notes_y = PAGE_H - 60 - (24 + 6 * 15.0)
    canvas.line(MARGIN, notes_y - 16, PAGE_W - MARGIN, notes_y - 16, FAINT, 0.9)
    canvas.text(MARGIN, notes_y, "HOW TO READ THE DIAGRAM", 10.0, True, MUTED)
    notes = [
        "Solid boxes are tables. Dashed boxes are the two read-only views and the external auth table.",
        "PK marks a primary key, UQ a single-column unique constraint; composite keys list every key column.",
        "Page 1 groups the tables by area and counts the keys that cross between areas.",
        "Detail pages draw each area large. A connector runs from the child column, through the gutter, to the parent",
        "column its arrow head touches. Keys that leave the page are listed at the bottom of that page.",
        "Views hold no data and have no foreign keys; they read the tables underneath them.",
    ]
    for i, note in enumerate(notes):
        canvas.text(MARGIN, notes_y + 24 + i * 15.0, note, 9.4, False, INK, width=PAGE_W - 2 * MARGIN)

    draw_chrome(
        canvas,
        page_no,
        page_total,
        "Foreign keys and schema facts",
        "%d constraints read from pg_constraint at the same time as the diagram. "
        "Each line joins a child column to the parent row it points at." % len(model.fks),
    )
    return {
        "id": "keys",
        "title": "Foreign keys and schema facts",
        "subtitle": "%d foreign keys, one per line." % len(model.fks),
        "kind": "keys",
        "ops": canvas_to_ops(canvas),
    }


# --------------------------------------------------------------------------
# PDF container
# --------------------------------------------------------------------------


def write_pdf(path, canvases):
    objects = []

    def add(body):
        objects.append(body)
        return len(objects)

    catalog_id = add(b"")
    pages_id = add(b"")
    font_regular = add(
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
    )
    font_bold = add(
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"
    )

    kids = []
    for canvas in canvases:
        stream = canvas_to_pdf_stream(canvas).encode("latin-1", "replace")
        content_id = add(
            b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"
        )
        page_id = add(
            (
                "<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %s %s] "
                "/Resources << /Font << /F1 %d 0 R /F2 %d 0 R >> >> /Contents %d 0 R >>"
                % (pages_id, fmt(PAGE_W), fmt(PAGE_H), font_regular, font_bold, content_id)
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


def write_layout(path, model, pages):
    payload = {
        "capturedOn": model.schema["capturedOn"],
        "source": "hosted Supabase project %s, schema public" % model.schema["supabaseProject"],
        "width": round(PAGE_W, 2),
        "height": round(PAGE_H, 2),
        "groups": {g: model.groups[g] for g in model.order},
        "tableCount": sum(1 for r in model.relations if r.kind == "table"),
        "viewCount": sum(1 for r in model.relations if r.kind == "view"),
        "foreignKeyCount": len(model.fks),
        "relations": [
            {
                "name": r.name,
                "kind": r.kind,
                "group": r.group,
                "columns": [
                    {
                        "name": c["name"],
                        "type": c["type"],
                        "pk": c["pk"],
                        "uq": c["uq"],
                        "note": bool(c.get("note")),
                    }
                    for c in r.columns
                ],
            }
            for r in model.relations
        ],
        "relationships": [
            "%s.%s -> %s.%s" % (fk["child"], fk["child_col"], fk["parent"], fk["parent_col"])
            for fk in model.fks
        ],
        "pages": pages,
    }
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(payload, handle, separators=(",", ":"), ensure_ascii=True)
        handle.write("\n")
    return os.path.getsize(path)


def main():
    with open(SCHEMA, "r", encoding="utf-8") as handle:
        schema = json.load(handle)
    model = Model(schema)

    page_total = 1 + len(DETAIL_PAGES) + 1
    pages = [build_map(model, 1, page_total)]
    canvases = []
    # Rebuild the map canvas for the PDF writer (it is the same ops).
    for index, groups in enumerate(DETAIL_PAGES):
        pages.append(build_detail(model, groups, index + 2, page_total))
    pages.append(build_keys_page(model, page_total, page_total))

    # Replay the recorded ops into a Canvas so the PDF/SVG writer shares one path.
    canvases = [ops_to_canvas(page["ops"]) for page in pages]
    size = write_pdf(OUT_PDF, canvases)

    with open(OUT_SVG, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(canvas_to_svg(canvases[0], PAGE_W, PAGE_H))
        handle.write("\n")

    layout_bytes = write_layout(OUT_LAYOUT, model, pages)

    print("schema: %d relations, %d foreign keys" % (len(model.relations), len(model.fks)))
    print("wrote %s (%d bytes, %d pages)" % (os.path.relpath(OUT_PDF, ROOT), size, len(pages)))
    print("wrote %s" % os.path.relpath(OUT_SVG, ROOT))
    print(
        "wrote %s (%d bytes, %d pages)"
        % (os.path.relpath(OUT_LAYOUT, ROOT), layout_bytes, len(pages))
    )


def ops_to_canvas(ops):
    canvas = Canvas()
    for op in ops:
        if op[0] == "r":
            _, x, y, w, h, fill, stroke, lw, dash, radius = op
            canvas.rect(x, y, w, h, _unhex(fill), _unhex(stroke), lw, dash, radius)
        elif op[0] == "l":
            _, x1, y1, x2, y2, color, lw, dash = op
            canvas.line(x1, y1, x2, y2, _unhex(color), lw, dash)
        elif op[0] == "t":
            _, x, y, s, size, bold, color = op
            canvas.text(x, y, s, size, bold, _unhex(color))
    return canvas


def _unhex(value):
    if value is None:
        return None
    return tuple(int(value[i : i + 2], 16) / 255.0 for i in (1, 3, 5))


if __name__ == "__main__":
    main()
