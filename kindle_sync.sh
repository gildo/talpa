#!/bin/bash
set -euo pipefail

KINDLE_MOUNT="${KINDLE_MOUNT:-$(findmnt -rno TARGET -S LABEL=Kindle 2>/dev/null || echo "")}"
DATA_DIR="data"
SNAPSHOT_DIR="$DATA_DIR/snapshots"
DEST="$DATA_DIR/KindleReader.sqlite"

KRDS_REPO="https://github.com/K-R-D-S/KRDS.git"
KRDS_LOCAL="$DATA_DIR/.krds"

VOCAB_DB="$KINDLE_MOUNT/system/vocabulary/vocab.db"
CLIPPINGS=$(find "$KINDLE_MOUNT/documents" -name "My Clippings.txt" -print -quit 2>/dev/null || echo "")
KOREADER_DB="$KINDLE_MOUNT/koreader/settings/statistics.sqlite3"
COLLECTIONS="$KINDLE_MOUNT/system/collections.json"

if [ ! -d "$KINDLE_MOUNT" ]; then
    echo "Error: Kindle not mounted at $KINDLE_MOUNT"
    exit 1
fi

mkdir -p "$DATA_DIR" "$SNAPSHOT_DIR"

# --- Step 1: Create database with schema ---
echo "Creating $DEST..."
rm -f "$DEST"
sqlite3 "$DEST" <<'SQL'
-- KRDS data: per-book reading statistics
CREATE TABLE kindle_books (
    book_name TEXT PRIMARY KEY,
    total_time INTEGER,
    total_words INTEGER,
    total_percent REAL,
    book_words INTEGER,
    last_position TEXT,
    last_read TEXT
);

-- KRDS data: timestamped reading positions
CREATE TABLE kindle_page_history (
    book_name TEXT NOT NULL,
    position TEXT NOT NULL,
    time TEXT NOT NULL,
    FOREIGN KEY(book_name) REFERENCES kindle_books(book_name)
);

-- Vocabulary lookups (from vocab.db)
CREATE TABLE vocab_lookups (
    word TEXT NOT NULL,
    stem TEXT,
    language TEXT,
    book_title TEXT,
    book_author TEXT,
    book_asin TEXT,
    usage_text TEXT,
    timestamp INTEGER,
    lookup_date TEXT
);

-- My Clippings.txt
CREATE TABLE clippings (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    book_title TEXT NOT NULL,
    book_author TEXT,
    clip_type TEXT NOT NULL,
    page INTEGER,
    location_start INTEGER,
    location_end INTEGER,
    added_date TEXT,
    content TEXT,
    UNIQUE(book_title, clip_type, location_start, added_date)
);

-- KOReader data
CREATE TABLE koreader_books (
    id INTEGER PRIMARY KEY,
    title TEXT,
    authors TEXT,
    pages INTEGER,
    language TEXT,
    md5 TEXT,
    total_read_time INTEGER,
    total_read_pages INTEGER,
    last_open INTEGER
);

CREATE TABLE koreader_page_stats (
    id_book INTEGER NOT NULL,
    page INTEGER NOT NULL,
    start_time INTEGER NOT NULL,
    duration INTEGER NOT NULL,
    total_pages INTEGER NOT NULL
);

-- Book collections (from collections.json)
CREATE TABLE collections (
    collection TEXT NOT NULL,
    item_id TEXT NOT NULL
);
SQL

# --- Step 2: Parse KRDS files ---
echo "Parsing KRDS files..."

# Ensure KRDS library is available
if [ ! -d "$KRDS_LOCAL" ]; then
    git clone --depth 1 "$KRDS_REPO" "$KRDS_LOCAL" 2>/dev/null
fi

KRDS_SQL=$(find "$KINDLE_MOUNT/documents" -name '*.azw3f' -o -name '*.yjf' \
    | KRDS_PATH="$KRDS_LOCAL" python3 kindle_parse_krds.py)

echo "$KRDS_SQL" | sqlite3 "$DEST"

BOOKS=$(sqlite3 "$DEST" "SELECT count(*) FROM kindle_books;")
HISTORY=$(sqlite3 "$DEST" "SELECT count(*) FROM kindle_page_history;")
HOURS=$(sqlite3 "$DEST" "SELECT sum(total_time) / 3600 FROM kindle_books;")
echo "  $BOOKS books, $HISTORY page history entries, ${HOURS}h total"

# --- Step 3: Import vocab.db ---
if [ -f "$VOCAB_DB" ]; then
    echo "Importing vocabulary lookups..."
    sqlite3 "$DEST" <<SQL
ATTACH DATABASE '$VOCAB_DB' AS vocab;

INSERT INTO vocab_lookups (word, stem, language, book_title, book_author, book_asin, usage_text, timestamp, lookup_date)
SELECT
    w.word,
    w.stem,
    w.lang,
    b.title,
    b.authors,
    b.asin,
    l.usage,
    l.timestamp,
    datetime(l.timestamp / 1000, 'unixepoch', 'localtime')
FROM vocab.LOOKUPS l
JOIN vocab.WORDS w ON l.word_key = w.id
JOIN vocab.BOOK_INFO b ON l.book_key = b.id;

DETACH DATABASE vocab;
SQL
    VOCAB=$(sqlite3 "$DEST" "SELECT count(*) FROM vocab_lookups;")
    echo "  $VOCAB vocabulary lookups"
else
    echo "  vocab.db not found, skipping"
fi

# --- Step 4: Parse My Clippings.txt ---
if [ -f "$CLIPPINGS" ]; then
    echo "Parsing My Clippings.txt..."
    python3 kindle_parse_clippings.py "$CLIPPINGS" | sqlite3 "$DEST"
    CLIPS=$(sqlite3 "$DEST" "SELECT count(*) FROM clippings;")
    echo "  $CLIPS clippings"
else
    echo "  My Clippings.txt not found, skipping"
fi

# --- Step 5: Import KOReader stats ---
if [ -f "$KOREADER_DB" ]; then
    echo "Importing KOReader statistics..."
    sqlite3 "$DEST" <<SQL
ATTACH DATABASE '$KOREADER_DB' AS kr;

INSERT INTO koreader_books (id, title, authors, pages, language, md5, total_read_time, total_read_pages, last_open)
SELECT id, title, authors, pages, language, md5, total_read_time, total_read_pages, last_open
FROM kr.book;

INSERT INTO koreader_page_stats (id_book, page, start_time, duration, total_pages)
SELECT id_book, page, start_time, duration, total_pages
FROM kr.page_stat_data;

DETACH DATABASE kr;
SQL
    KR_BOOKS=$(sqlite3 "$DEST" "SELECT count(*) FROM koreader_books;")
    KR_PAGES=$(sqlite3 "$DEST" "SELECT count(*) FROM koreader_page_stats;")
    echo "  $KR_BOOKS books, $KR_PAGES page stats"
else
    echo "  KOReader stats not found, skipping"
fi

# --- Step 6: Import collections ---
if [ -f "$COLLECTIONS" ]; then
    echo "Importing collections..."
    python3 -c "
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
for key, val in data.items():
    collection = key.split('@')[0]
    for item in val.get('items', []):
        esc_c = collection.replace(\"'\", \"''\")
        esc_i = item.replace(\"'\", \"''\")
        print(f\"INSERT INTO collections VALUES ('{esc_c}', '{esc_i}');\")
" "$COLLECTIONS" | sqlite3 "$DEST"
    COLLS=$(sqlite3 "$DEST" "SELECT count(DISTINCT collection) FROM collections;")
    ITEMS=$(sqlite3 "$DEST" "SELECT count(*) FROM collections;")
    echo "  $COLLS collections, $ITEMS items"
else
    echo "  collections.json not found, skipping"
fi

# --- Step 7: Snapshot ---
SNAPSHOT="$SNAPSHOT_DIR/KindleReader-$(date +%Y%m%d-%H%M%S).sqlite"
cp "$DEST" "$SNAPSHOT"
echo ""
echo "Done. Snapshot: $SNAPSHOT"
