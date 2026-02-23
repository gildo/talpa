#!/bin/bash
set -euo pipefail

DB="data/KoboReader.sqlite"

if [ ! -f "$DB" ]; then
    echo "Error: $DB not found. Run ./sync.sh first."
    exit 1
fi

DBS=("$DB")
[ -f "data/KindleReader.sqlite" ] && DBS+=("data/KindleReader.sqlite")

URL="http://localhost:8001"

uvx --with datasette-dashboards --with datasette-vega datasette serve "${DBS[@]}" \
    --metadata metadata.yaml \
    --template-dir templates \
    --static static:static \
    --setting default_page_size 50 \
    --port 8001 \
    "$@" &

# Wait for server to start, then open dashboard
for i in $(seq 1 30); do
    if curl -s -o /dev/null "$URL" 2>/dev/null; then
        xdg-open "$URL"
        break
    fi
    sleep 0.2
done

wait
