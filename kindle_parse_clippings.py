#!/usr/bin/env python3
"""Parse Kindle My Clippings.txt and output SQL INSERTs.

Handles Italian locale dates and clipping types.
Usage: python3 kindle_parse_clippings.py "path/to/My Clippings.txt"
"""

import re
import sys

ITALIAN_MONTHS = {
    "gennaio": "01", "febbraio": "02", "marzo": "03", "aprile": "04",
    "maggio": "05", "giugno": "06", "luglio": "07", "agosto": "08",
    "settembre": "09", "ottobre": "10", "novembre": "11", "dicembre": "12",
}

TYPE_MAP = {
    "evidenziazione": "highlight",
    "nota": "note",
    "segnalibro": "bookmark",
}


def parse_italian_date(s):
    """Parse 'martedì 26 settembre 2017 23:24:11' -> '2017-09-26T23:24:11'"""
    m = re.match(r"\w+\s+(\d+)\s+(\w+)\s+(\d{4})\s+(\d+:\d+:\d+)", s)
    if not m:
        return None
    day, month_name, year, time = m.groups()
    month = ITALIAN_MONTHS.get(month_name.lower())
    if not month:
        return None
    return f"{year}-{month}-{int(day):02d}T{time}"


def parse_title_author(line):
    """Extract title and author from first line. Author is in last parentheses."""
    line = line.lstrip("\ufeff").strip()
    m = re.match(r"^(.+)\s+\(([^)]+)\)\s*$", line)
    if m:
        return m.group(1).strip(), m.group(2).strip()
    return line, None


def parse_metadata(line):
    """Parse the metadata line for clip type, page, position, and date."""
    line = line.strip().lstrip("- ").strip()

    clip_type = None
    for it_type, en_type in TYPE_MAP.items():
        if it_type in line.lower():
            clip_type = en_type
            break
    if not clip_type:
        return None

    page = None
    m = re.search(r"pagina\s+(\d+)", line)
    if m:
        page = int(m.group(1))

    loc_start = loc_end = None
    m = re.search(r"posizione\s+(\d+)(?:-(\d+))?", line)
    if m:
        loc_start = int(m.group(1))
        loc_end = int(m.group(2)) if m.group(2) else loc_start

    added_date = None
    m = re.search(r"Aggiunto in data\s+(.+)$", line)
    if m:
        added_date = parse_italian_date(m.group(1).strip())

    return clip_type, page, loc_start, loc_end, added_date


def sql_escape(s):
    if s is None:
        return "NULL"
    return "'" + str(s).replace("'", "''") + "'"


def main():
    if len(sys.argv) > 1:
        with open(sys.argv[1], "r", encoding="utf-8-sig") as f:
            content = f.read()
    else:
        content = sys.stdin.read()

    entries = content.split("==========")

    for entry in entries:
        lines = entry.strip().split("\n")
        if len(lines) < 2:
            continue

        title, author = parse_title_author(lines[0])
        meta = parse_metadata(lines[1])
        if not meta:
            continue
        clip_type, page, loc_start, loc_end, added_date = meta

        # Content is everything after the blank line (line index 2+)
        content_text = "\n".join(lines[3:]).strip() if len(lines) > 3 else None
        if clip_type == "bookmark":
            content_text = None

        print(
            f"INSERT OR IGNORE INTO clippings "
            f"(book_title, book_author, clip_type, page, location_start, location_end, added_date, content) "
            f"VALUES ({sql_escape(title)}, {sql_escape(author)}, {sql_escape(clip_type)}, "
            f"{sql_escape(page)}, {sql_escape(loc_start)}, {sql_escape(loc_end)}, "
            f"{sql_escape(added_date)}, {sql_escape(content_text)});"
        )


if __name__ == "__main__":
    main()
