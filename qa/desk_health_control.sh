#!/bin/zsh
set -euo pipefail

CLI=/Applications/Spaceman.app/Contents/MacOS/spaceman

die() { print -u2 -- "FAIL: $*"; exit 1; }
companion_pid() {
  local pid=$1
  [[ "$pid" == <-> ]] || die "companion PID must be numeric"
  local command
  command=$(ps -p "$pid" -o comm=) || die "companion PID $pid is not running"
  [[ "${command:t}" == SpaceTapCompanion ]] || die "PID $pid is not SpaceTapCompanion"
}

case ${1:-} in
  snapshot-focus)
    [[ $# == 2 ]] || die "usage: $0 snapshot-focus OUTPUT.json"
    [[ -x "$CLI" ]] || die "installed Spaceman CLI not found"
    debug=$($CLI ctl debug)
    frontmost=$(osascript -e 'tell application "System Events" to unix id of first application process whose frontmost is true')
    jq -n --argjson debug "$debug" --argjson frontmost "$frontmost" \
      '{frontmost_pid:$frontmost,active_workspaces:$debug.active_workspaces,focused_window:$debug.focused}' > "$2"
    ;;
  assert-focus)
    [[ $# == 3 ]] || die "usage: $0 assert-focus BEFORE.json AFTER.json"
    cmp -s "$2" "$3" || { diff -u "$2" "$3"; die "frontmost app, active workspace, or focused window changed"; }
    ;;
  hold-workspace)
    [[ $# == 2 && -S "$2/control.sock" ]] || die "usage: $0 hold-workspace PRIVATE_SUPPORT_DIR"
    : > "$2/hold-debug"
    ;;
  release-workspace)
    [[ $# == 2 ]] || die "usage: $0 release-workspace PRIVATE_SUPPORT_DIR"
    rm -f "$2/hold-debug"
    ;;
  hold-replies)
    [[ $# == 2 ]] || die "usage: $0 hold-replies COMPANION_PID"
    companion_pid "$2"
    kill -STOP "$2"
    ;;
  release-replies)
    [[ $# == 2 ]] || die "usage: $0 release-replies COMPANION_PID"
    companion_pid "$2"
    kill -CONT "$2"
    ;;
  now)
    python3 -c 'import time; print(f"{time.monotonic():.6f}")'
    ;;
  *)
    die "usage: $0 {snapshot-focus|assert-focus|hold-workspace|release-workspace|hold-replies|release-replies|now} ..."
    ;;
esac
