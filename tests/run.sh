#!/bin/sh
# Run every test from the addon root: sh tests/run.sh
cd "$(dirname "$0")/.." || exit 1
status=0
for t in tests/test_*.lua; do
    printf '%s: ' "$t"
    lua5.1 "$t" || status=1
done
exit $status
