#!/bin/bash
set -euo pipefail

KOBO_MOUNT="${KOBO_MOUNT:-$(findmnt -rno TARGET -S LABEL=KOBOeReader 2>/dev/null || echo "")}"
KOBO_DB="$KOBO_MOUNT/.kobo/KoboReader.sqlite"
KOBO_BACKUP="$KOBO_MOUNT/.kobo/KoboReader.sqlite.backup"
DATA_DIR="data"
SNAPSHOT_DIR="$DATA_DIR/snapshots"
DEST="$DATA_DIR/KoboReader.sqlite"

if [ ! -d "$KOBO_MOUNT" ]; then
    echo "Error: Kobo not mounted at $KOBO_MOUNT"
    exit 1
fi

if [ ! -f "$KOBO_DB" ]; then
    echo "Error: Database not found at $KOBO_DB"
    exit 1
fi

mkdir -p "$DATA_DIR" "$SNAPSHOT_DIR"

# --- Step 1: Backup the raw DB before touching anything ---
echo "Backing up database on Kobo..."
cp "$KOBO_DB" "$KOBO_BACKUP"
echo "  Kobo backup: $KOBO_BACKUP"

echo "Exporting database (dump + reimport)..."
rm -f "$DEST"
sqlite3 "$KOBO_DB" ".dump" | sqlite3 "$DEST"
echo "  Local clean copy: $DEST"

SNAPSHOT="$SNAPSHOT_DIR/KoboReader-$(date +%Y%m%d-%H%M%S).sqlite"
cp "$DEST" "$SNAPSHOT"
echo "  Snapshot: $SNAPSHOT"

# --- Step 2: Install trigger to prevent AnalyticsEvents purge ---

TRIGGER_EXISTS=$(sqlite3 "$KOBO_DB" "SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name='PreserveAnalyticsEvents';")

if [ "$TRIGGER_EXISTS" -eq 0 ]; then
    echo "Installing PreserveAnalyticsEvents trigger on Kobo..."
    sqlite3 "$KOBO_DB" "
      CREATE TRIGGER PreserveAnalyticsEvents
      BEFORE DELETE ON AnalyticsEvents
      BEGIN
        SELECT RAISE(IGNORE);
      END;
    "
    echo "  Trigger installed. AnalyticsEvents will no longer be purged on sync."
else
    echo "PreserveAnalyticsEvents trigger already installed."
fi

# --- Summary ---
BOOKS=$(sqlite3 "$DEST" "SELECT count(*) FROM content WHERE ContentType=6 AND ContentID LIKE 'file://%';")
READ=$(sqlite3 "$DEST" "SELECT count(*) FROM content WHERE ContentType=6 AND ContentID LIKE 'file://%' AND TimeSpentReading > 0;")
EVENTS=$(sqlite3 "$DEST" "SELECT count(*) FROM AnalyticsEvents WHERE Type='LeaveContent';")
echo ""
echo "Done. $BOOKS books on device, $READ with reading time, $EVENTS reading events."
