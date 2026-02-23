#!/usr/bin/env python3
"""Parse Kindle KRDS files (.azw3f/.yjf) and output SQL INSERTs.

Reads file paths from stdin (one per line). For each file, extracts:
- timer.model: totalTime, totalWords, totalPercent
- book.info.store: numberOfWords
- lpr: last read position + timestamp
- page.history.store: timestamped reading positions

Requires krds.py on sys.path (set KRDS_PATH env var).
"""

import json
import logging
import os
import re
import sys

sys.path.insert(0, os.environ.get("KRDS_PATH", "."))
from krds import KindleReaderDataStore

logging.disable(logging.CRITICAL)


def sql_escape(s):
    if s is None:
        return "NULL"
    return "'" + str(s).replace("'", "''") + "'"


def extract_book_name(path):
    """Extract book name from .sdr folder in the path."""
    match = re.search(r"/([^/]+)\.sdr/", path)
    if not match:
        return None
    return match.group(1)


def get_timer_model(result):
    """Find timer.model whether top-level or nested in timer.data.store."""
    tm = result.get("timer.model")
    if tm:
        return tm
    for key in ("timer.data.store", "timer.data.store.v2"):
        tds = result.get(key)
        if tds:
            rtm = tds.get("readingTimerModel", {})
            if isinstance(rtm, dict):
                tm = rtm.get("timer.model")
                if tm:
                    return tm
    return None


def process_file(path):
    with open(path, "rb") as f:
        data = f.read()

    result = KindleReaderDataStore(logging, data).deserialize()
    book_name = extract_book_name(path)
    if not book_name:
        return

    tm = get_timer_model(result)
    if not tm or tm.get("totalTime", 0) == 0:
        return

    total_time = int(tm["totalTime"] / 1000)  # ms -> seconds
    total_words = int(tm.get("totalWords", 0))
    total_percent = tm.get("totalPercent", 0)

    bi = result.get("book.info.store", {})
    book_words = bi.get("numberOfWords") if isinstance(bi, dict) else None

    lpr = result.get("lpr", {})
    last_position = lpr.get("position") if isinstance(lpr, dict) else None
    last_read = lpr.get("time") if isinstance(lpr, dict) else None

    print(
        f"INSERT OR IGNORE INTO kindle_books VALUES ("
        f"{sql_escape(book_name)}, {total_time}, {total_words}, {total_percent}, "
        f"{sql_escape(book_words)}, {sql_escape(last_position)}, {sql_escape(last_read)});"
    )

    page_history = result.get("page.history.store", [])
    if isinstance(page_history, list):
        for entry in page_history:
            pos = entry.get("position")
            time = entry.get("time")
            if pos and time:
                print(
                    f"INSERT INTO kindle_page_history VALUES ("
                    f"{sql_escape(book_name)}, {sql_escape(pos)}, {sql_escape(time)});"
                )


def main():
    for line in sys.stdin:
        path = line.strip()
        if not path:
            continue
        try:
            process_file(path)
        except Exception as e:
            print(f"-- Error processing {path}: {e}", file=sys.stderr)


if __name__ == "__main__":
    main()
