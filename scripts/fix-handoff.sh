#!/bin/zsh
# Fix Universal Clipboard (copy on Mac, paste on iPhone) when it stops working.
#
# Cause seen on 2026-12-11: identityservicesd got stuck and logged
# "sendPacketBuffer error 6" every second, so the iPhone could see the new
# clipboard but could not fetch it. Restarting the daemons below fixed it;
# launchd relaunches them immediately. iMessage/FaceTime may drop for a few
# seconds.
#
# Usage:
#   fix-handoff          restart the Handoff daemons, then report errors
#   fix-handoff check    only report errors from the last minute

LOG=/usr/bin/log  # plain `log` is shadowed in this zsh setup

count() {  # count <log-show-time-args...> -- <process> <message>
  local proc=$2 msg=$3
  shift 3
  $LOG show "$@" --predicate "process == \"$proc\" AND eventMessage CONTAINS \"$msg\"" 2>/dev/null \
    | grep -c "$msg"
}

report() {  # report <log-show-time-args...>
  echo "  IDS tunnel errors (sendPacketBuffer error 6): $(count -- identityservicesd 'sendPacketBuffer error' "$@")"
  echo "  Handoff decrypt errors (no identity):         $(count -- sharingd 'Unable to decrypt' "$@")"
}

case "$1" in
  check)
    echo "Last minute:"
    report --last 1m
    ;;
  ""|fix)
    echo "Before restart (last minute):"
    report --last 1m
    start=$(date '+%Y-%m-%d %H:%M:%S')
    killall identityservicesd sharingd rapportd useractivityd 2>/dev/null
    echo "Restarted Handoff daemons at $start. Waiting 30s..."
    sleep 30
    echo "Since restart:"
    report --start "$start"
    echo "Both counts should be 0. Copy something on the Mac and paste on the iPhone."
    echo "Still broken: turn Handoff off on both devices, restart both, turn it back on."
    ;;
  *)
    echo "Usage: fix-handoff [check]" >&2
    exit 1
    ;;
esac
