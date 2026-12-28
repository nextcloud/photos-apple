#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: MIT
#
# watch-tests.sh <log> <minutes> <folder> <command…>: runs a test command and stops it when it says nothing for <minutes>
# while tests are running. Before that, it writes to <folder> what every test process is doing, so that a hang can be
# found; without it, the job only runs into its time limit.
set -uo pipefail
LOG=$1 LIMIT=$(($2 * 60)) OUT=$3
shift 3
mkdir -p "$OUT"
: > "$LOG"
"$@" > >(tee "$LOG") 2>&1 &
TESTS=$!
SIZE=0 QUIET=0
while kill -0 "$TESTS" 2>/dev/null; do
  sleep 10
  NOW=$(wc -c < "$LOG")
  # Between two test bundles and after the last one, xcodebuild may be silent for many minutes; that is no hang.
  STARTED=$(grep -c "Test run started" "$LOG")
  ENDED=$(grep -c "Test run with .* after" "$LOG")
  if [ "$NOW" -eq "$SIZE" ] && [ "$STARTED" -gt "$ENDED" ]; then QUIET=$((QUIET + 10)); else QUIET=0; fi
  SIZE=$NOW
  if [ "$QUIET" -ge "$LIMIT" ]; then
    echo "::error::The tests said nothing for $((LIMIT / 60)) minutes and were stopped. The samples are in the artifact."
    top -l 2 -s 3 -n 12 -o cpu -stats pid,command,cpu,mem,time | tail -13
    for PID in $(pgrep xctest); do
      sample "$PID" 5 -file "$OUT/xctest-$PID.txt" > /dev/null 2>&1
      echo "--- Main thread of xctest $PID"
      sed -n '/com.apple.main-thread/,/^    [0-9]* Thread/p' "$OUT/xctest-$PID.txt" | head -60
    done
    kill "$TESTS"
    pkill xctest # not stopped with xcodebuild, and it keeps the log open
    exit 1
  fi
done
wait "$TESTS"
