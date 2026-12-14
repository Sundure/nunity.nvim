#!/usr/bin/env sh
SELF="$0"
if command -v readlink >/dev/null 2>&1; then
    RESOLVED="$(readlink -f "$SELF" 2>/dev/null)"
    if [ -n "$RESOLVED" ]; then
        SELF="$RESOLVED"
    fi
fi
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$SELF")" && pwd)"
exec nvim -l "$SCRIPT_DIR/../lua/nunity/launcher.lua" "$@"
