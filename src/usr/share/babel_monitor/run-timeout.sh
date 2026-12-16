#!/bin/sh
# Hard-timeout wrapper so a hung child cannot block babel-monitord's uloop.
# Usage: run-timeout.sh SECONDS CMD [ARG...]
# Exit: child's status, or 124 if killed by the watchdog (GNU timeout-like).
#
# Note: do not close inherited fds here; closing high fds from a shell script
# can truncate the script reader on dash/busybox. The watchdog kill is what
# restores the control socket if a child hangs.
set -eu
SEC=${1:-5}
shift
[ "$#" -ge 1 ] || exit 1
set +e
"$@" &
pid=$!
(
	sleep "$SEC"
	kill -TERM "$pid" 2>/dev/null
	sleep 1
	kill -KILL "$pid" 2>/dev/null
) &
w=$!
wait "$pid"
rc=$?
kill -KILL "$w" 2>/dev/null
wait "$w" 2>/dev/null
# wait(2) status for signal death is 128+sig (TERM=143, KILL=137).
if [ "$rc" -eq 137 ] || [ "$rc" -eq 143 ]; then
	exit 124
fi
exit "$rc"
