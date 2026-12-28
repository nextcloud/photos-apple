#!/bin/bash
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: MIT
#
# settle-simulator.sh <udid> [minutes]: boots a simulator and waits until the machine is calm again.
#
# The first start of a simulator keeps a small runner busy for many minutes (system services, caches). Tests started
# meanwhile are slow enough to fail. The log shows what the machine was busy with. Never fails because of the waiting:
# after [minutes] (20) the tests get their chance anyway.
set -euo pipefail
UDID=$1
END=$(($(date +%s) + ${2:-20} * 60))
xcrun simctl boot "$UDID" 2>/dev/null || true # it may be booted already
xcrun simctl bootstatus "$UDID" -b
CALM=0
while [ "$(date +%s)" -lt "$END" ]; do
  # The second sample: the first one of top has no CPU figures.
  TOP=$(top -l 2 -s 5 -n 6 -o cpu -stats command,cpu,mem,time)
  IDLE=$(echo "$TOP" | grep "CPU usage" | tail -1 | sed -E 's/.* ([0-9]+)(\.[0-9]+)?% idle.*/\1/')
  MEMORY=$(echo "$TOP" | grep PhysMem | tail -1 | sed 's/^PhysMem: //')
  echo "$(date +%T) idle ${IDLE}% $(sysctl -n vm.loadavg) $MEMORY | $(echo "$TOP" | tail -6 | awk '{print $(NF-3) " " $(NF-2) "% " $(NF-1)}' | paste -sd ';' -)"
  if [ "$IDLE" -ge 50 ]; then CALM=$((CALM + 1)); else CALM=0; fi
  if [ "$CALM" -ge 3 ]; then
    echo "The simulator is ready."
    exit 0
  fi
  sleep 15
done
echo "::warning::The simulator did not calm down in time; the tests start anyway."
