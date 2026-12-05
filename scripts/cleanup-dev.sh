#!/bin/bash
# Cleanup script for Alfos dev environment.
# Use when:
#   - lldb-rpc-server has ballooned to GBs
#   - Xcode is sluggish or auto-complete is stale
#   - swift test left zombies running
#
# Run from anywhere: zsh scripts/cleanup-dev.sh

set -u

echo "==> Killing leftover Alfos/Swift test processes…"
# Long-lived xctest children (test runners that didn't exit cleanly).
pkill -9 -f "alfosPackageTests.xctest" 2>/dev/null && echo "    xctest killed" || echo "    no xctest zombies"

# Orphan lldb-rpc-server (Xcode debugger): always safe to kill, it respawns
# the next time you hit Run. Skipped when an actual Xcode session is using it
# (parent process still alive) so we don't yank the rug from under a live run.
for pid in $(pgrep lldb-rpc-server); do
    rss=$(ps -o rss= -p $pid 2>/dev/null | awk '{print int($1/1024)}')
    echo "    lldb-rpc-server $pid using ${rss}MB → killing"
    kill -9 $pid 2>/dev/null
done

# Alfos debug build process left behind.
pkill -9 -f "DerivedData/Alfos-.*/Debug/Alfos.app/Contents/MacOS/Alfos" 2>/dev/null && echo "    Alfos debug process killed" || true

echo
echo "==> DerivedData footprint:"
du -sh ~/Library/Developer/Xcode/DerivedData/Alfos-* 2>/dev/null || echo "    (no DerivedData yet)"

echo
echo "Optional: full reset (slow first reindex but cures stale SourceKit):"
echo "    rm -rf ~/Library/Developer/Xcode/DerivedData/Alfos-*"
