# Physical iPad health acceptance

This procedure closes harrisrobin/spacetap#21 only after #20 is integrated. It
proves the two independent six-second deadlines on a physical iPad over Wi-Fi.
Simulator and iPhone results do not count.

## Safety and evidence boundary

Run only a freshly built `SpaceTapCompanion` from the exact integration commit
being accepted. Quit any other companion first. The QA companion alone receives
`SPACEMAN_APPLICATION_SUPPORT` pointing at a mode-0700 temporary directory. The
read-only proxy accepts only `status` and `debug`; it never sends a Spaceman
mutation. A `hold-debug` marker delays only workspace replies, indefinitely,
while status queries and authenticated companion replies continue.

The silent-Mac check sends `SIGSTOP` and `SIGCONT` only to the recorded QA
companion PID. The helper refuses any PID whose executable is not named
`SpaceTapCompanion`. Always install the cleanup trap below before a hold.

Do not print, log, screenshot, or pass a pairing invitation through shell
arguments or environment variables. Pair using the production QR or paste UI.

Run all commands after the focus baseline from a second controller over SSH, or
pre-schedule them in a background job before restoring the target Mac window.
Do not activate Terminal between the before and after snapshots. A second
Terminal window on the same Mac is not an independent controller: activating it
changes the frontmost app and invalidates the proof.

## 1. Preflight after #20 lands

Start with a clean checkout at the final integration head. Record that commit.

```sh
git status --short
git rev-parse HEAD
xcrun devicectl list devices
swift test --package-path Packages/SpaceTapCore
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTap -destination 'generic/platform=iOS' build
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion -destination 'platform=macOS' test
python3 -m unittest qa/tests/test_spaceman_read_proxy.py
```

The device list must show the intended iPad with `Reality` equal to `physical`
and an available/connected state. Record its name, model, iPadOS version,
connection route, Mac model, macOS version, Wi-Fi SSID or a redacted network
description, and the final commit. Stop here if only simulators or an iPhone are
available.

Build and install the iPad app from that same commit with the development team
and bundle identifier selected in Xcode. Build the Mac companion into an
isolated Derived Data directory, then set `COMPANION` to its executable:

```sh
DERIVED=$(mktemp -d /tmp/spacetap-21-derived.XXXXXX)
xcodebuild -project SpaceTap.xcodeproj -scheme SpaceTapCompanion \
  -destination 'platform=macOS' -derivedDataPath "$DERIVED" build
COMPANION="$DERIVED/Build/Products/Debug/SpaceTapCompanion.app/Contents/MacOS/SpaceTapCompanion"
test -x "$COMPANION"
```

Require Spaceman automatic mode and a healthy real read before launching QA:

```sh
SPACEMAN=/Applications/Spaceman.app/Contents/MacOS/spaceman
test "$($SPACEMAN ctl status | jq -r .mode)" = automatic
$SPACEMAN ctl debug >/dev/null
EVIDENCE=$(mktemp -d /tmp/spacetap-21-evidence.XXXXXX)
chmod 700 "$EVIDENCE"
```

## 2. Launch the isolated QA companion and pair once

```sh
SUPPORT=$(mktemp -d /tmp/spacetap-21-proxy.XXXXXX)
chmod 700 "$SUPPORT"
python3 qa/spaceman_read_proxy.py --support-dir "$SUPPORT" &
PROXY_PID=$!
while test ! -S "$SUPPORT/control.sock"; do sleep 0.05; done
SPACEMAN_APPLICATION_SUPPORT="$SUPPORT" "$COMPANION" &
COMPANION_PID=$!
cleanup() {
  rm -f "$SUPPORT/hold-debug"
  kill -CONT "$COMPANION_PID" 2>/dev/null || true
  kill "$COMPANION_PID" "$PROXY_PID" 2>/dev/null || true
  wait "$COMPANION_PID" "$PROXY_PID" 2>/dev/null || true
  rm -rf "$SUPPORT" "$DERIVED"
}
trap cleanup EXIT INT TERM
```

On the Mac choose **Pair an iPad**. On the physical iPad use the production QR
or paste control, allow Local Network access, and wait for **Workspace state
current**. Keep the narrow panel visible beside another app. Close the Mac menu
and workspace map. Do not type, switch workspaces, or change focus until both
checks finish.

From the second controller, capture the common baseline after the operator has
restored focus to the window under test:

```sh
qa/desk_health_control.sh snapshot-focus "$EVIDENCE/focus-before.json"
```

The snapshot records the frontmost app PID, active workspaces, and Spaceman's
exact focused physical window identity, without titles.

## 3. Hold only workspace debug

Arm the hold. Once the proxy records `debug-held`, extract the actual last
successful workspace observation from its monotonic log. Do not use the hold
start as a substitute for that evidence anchor:

```sh
tail -n 20 "$SUPPORT/proxy.log"
qa/desk_health_control.sh hold-workspace "$SUPPORT"
while ! tail -n 20 "$SUPPORT/proxy.log" | grep -q ' debug-held$'; do sleep 0.05; done
HOLD_STARTED=$(qa/desk_health_control.sh now)
LAST_WORKSPACE_OK=$(awk '$2 == "debug" && $3 == "ok" { value=$1 } END { print value }' "$SUPPORT/proxy.log")
test -n "$LAST_WORKSPACE_OK"
```

Leave the panel visible. Confirm authenticated Mac replies still arrive because
the label remains Mac-connected, then record the first visible **Mac connected ·
workspace state stale** observation:

```sh
STALE_OBSERVED=$(qa/desk_health_control.sh now)
printf 'last_workspace_ok=%s workspace_hold_started=%s stale_observed=%s\n' \
  "$LAST_WORKSPACE_OK" "$HOLD_STARTED" "$STALE_OBSERVED" \
  | tee "$EVIDENCE/workspace-times.txt"
```

Release the exact held query. The hold itself has no timeout:

```sh
qa/desk_health_control.sh release-workspace "$SUPPORT"
```

Verify **Workspace state current** returns without re-pairing. Record the first
visible recovery time. Compute the observed age from `LAST_WORKSPACE_OK`, not
`HOLD_STARTED`. The transition is bounded by the preceding non-stale sample and
the first stale sample. Report both ends and the sampling resolution; do not
present one timestamp as the controlled-clock result.

## 4. Hold only authenticated Mac replies

Wait for a fresh **Workspace state current** baseline. Confirm the proxy log is
still receiving successful real `debug` and `status` replies, then freeze only
the QA companion:

```sh
qa/desk_health_control.sh hold-replies "$COMPANION_PID"
REPLIES_HELD=$(qa/desk_health_control.sh now)
$SPACEMAN ctl status | tee "$EVIDENCE/status-while-companion-held.json"
test "$(jq -r .mode "$EVIDENCE/status-while-companion-held.json")" = automatic
$SPACEMAN ctl debug >/dev/null
```

The independent installed-CLI checks above prove Spaceman remains healthy while
the companion process alone is stopped. They bypass the QA proxy and do not
renew the iPad's authenticated-reply deadline.

Record the first visible **Mac not responding** observation:

```sh
SILENT_OBSERVED=$(qa/desk_health_control.sh now)
printf 'replies_held=%s silent_observed=%s\n' "$REPLIES_HELD" "$SILENT_OBSERVED" \
  | tee "$EVIDENCE/silent-times.txt"
```

Release only that PID:

```sh
qa/desk_health_control.sh release-replies "$COMPANION_PID"
```

Verify **Workspace state current** returns without re-pairing. Record the first
visible recovery time and manual sampling resolution.

The encrypted transport does not expose the time of the last authenticated
reply to this external harness. `REPLIES_HELD` is only a lower-bound anchor: the
actual last reply preceded it by between zero and one healthy polling period (3
seconds). Report the physical deadline as an interval widened by that phase
uncertainty and the manual sampling interval. Without an independent last-reply
timestamp in the tested build, say explicitly that exact six-second proof comes
only from the controlled-clock tests.

## 5. Prove focus and report without conflating clocks

```sh
qa/desk_health_control.sh snapshot-focus "$EVIDENCE/focus-after.json"
qa/desk_health_control.sh assert-focus \
  "$EVIDENCE/focus-before.json" "$EVIDENCE/focus-after.json"
```

The report must include:

1. Final commit and exact Mac/iPad physical devices and OS versions.
2. Pairing route, same Wi-Fi conditions, and confirmation that Mac menu/map
   stayed closed while the narrow iPad panel stayed visible.
3. For each check: healthy baseline, hold start, preceding sample, first matching
   status sample, release, first recovery sample, elapsed observation, and
   sampling resolution.
4. Workspace age relative to the actual last successful proxy `debug`; silent
   link age as a bound that includes up to 3 seconds of unknown request phase.
5. The successful independent installed `ctl status` and `ctl debug` while the
   companion was stopped, including automatic mode from the status response.
6. The exact controlled-clock deadline results from automated tests in a
   separate section. Physical observations are sampled bounds, not exact timer
   proof.
7. Confirmation that both recoveries reused the original pairing and that the
   focus snapshots were byte-identical.

Keep harrisrobin/spacetap#21 open if the physical iPad is absent, #20 is not in
the tested commit, either status is missing, recovery needs re-pairing, or focus
and active workspace differ.
