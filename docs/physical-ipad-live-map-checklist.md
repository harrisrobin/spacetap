# Live map desk checklist

Run this by hand on the physical iPad over Wi-Fi before the live map merges
(harrisrobin/spacetap#30). It checks what fixture and simulator tests cannot:
the real Mac keyboard, lock screen, Spaceman and iPad window sizes.

**Simulator results do not count.** Neither do results from an iPhone. Every step
below must be seen on the physical iPad.

**Never put a pairing invitation in a log, a screenshot or a shell argument.**
Pair only through the production QR code or the paste control. If the iPad is
already paired with this Mac, keep that pairing.

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version
- The commit under test (`git rev-parse HEAD`)
- The network: a Wi-Fi network name or a redacted description

## Set up

1. Build and install the iPad app and build the Mac companion from that commit.
   Quit any other copy of the companion, then launch the freshly built one.
2. Confirm Spaceman is in automatic mode and answering:
   `/Applications/Spaceman.app/Contents/MacOS/spaceman ctl status` reports `"mode":"automatic"`.
3. On the Mac, put the keyboard focus in a text window you will type in, and
   close the companion's menu and **Workspace Map** window.
4. Optional, for step 11's focus proof: from a second computer over SSH, run
   `qa/desk_health_control.sh snapshot-focus before.json` now and
   `qa/desk_health_control.sh assert-focus before.json after.json` at the end, as
   the [health acceptance procedure](physical-ipad-health-acceptance.md) explains.
   A Terminal window on the Mac itself would change the frontmost app.

## Steps

Each step names the iPad status label and what the map does. "Within one health
check" means within about 3 seconds.

1. **Open the panel.** Open Space Tap on the iPad beside another app, then drag
   the divider to make Space Tap as narrow as it goes.
   *Expect* **MacBook · Ready** with the Mac's name first, and the map undimmed below
   it: one group per display, a workspace card for each workspace with windows or
   on screen, in your configured order, the rest on the display's empty line,
   **On screen** on each display's visible workspace, one tile per tiled window.
2. **Check the cards against the Mac.** Open **Show Workspace Map** on the Mac,
   compare, then close it again.
   *Expect* the same displays, workspaces and apps. Tiles read top to bottom, then
   left to right. Empty workspaces are labels on the empty line, or say **Empty**
   on screen. A fullscreen layout shows the expand symbol after its label. Each tile shows its app's icon; until an icon
   arrives it shows the app's initial. A window Spaceman cannot identify shows a
   dashed outline.
3. **Switch workspaces with the Mac keyboard.** Keep typing in your text window
   and switch to another workspace with Spaceman's shortcut.
   *Expect* the **On screen** marker to move within one health check. The status
   stays **MacBook · Ready** and nothing needs refreshing.
4. **Change focus with the Mac keyboard.** Move focus to another tile with
   Spaceman's focus shortcut.
   *Expect* the focus outline to move to that tile within one health check.
5. **Pause and resume Spaceman.** Pause Spaceman from its menu bar item, wait
   10 seconds, then resume it.
   *Expect* **MacBook · Spaceman paused** with the map undimmed while paused, then
   **MacBook · Ready** again after resuming.
6. **Lock the Mac.** Lock the screen (Control-Command-Q) and wait 10 seconds.
   *Expect* **MacBook · Mac locked** within one health check and no map at all. If
   the Mac sleeps, the label changes to **MacBook · Mac not responding** and the
   map stays hidden.
7. **Unlock the Mac.**
   *Expect* the map to come back only with the current layout, never the one from
   before the lock first, and **MacBook · Ready** within a few seconds.
8. **Quit the companion.** Choose **Quit Space Tap** in the Mac menu.
   *Expect* **MacBook · Mac not responding** within 6 seconds, with the last map
   still visible but dimmed. It may appear sooner, at the next health check,
   because the closed listener refuses the connection.
9. **Relaunch the companion.**
   *Expect* the map to stay dimmed until the new companion session's map arrives,
   then **MacBook · Ready**, undimmed, without pairing again.
10. **Refresh the Mac's own map.** Choose **Show Workspace Map** in the Mac menu,
    press **Refresh**, then close the window and click back into your text window.
    *Expect* the map window to open and refresh without taking keyboard focus: the
    frontmost app and the keyboard-focused window are the same before and after
    **Refresh**.
11. **Check the Mac kept its place.** Throughout steps 1 to 9, the iPad was only
    watching.
    *Expect* the Mac kept its frontmost app and keyboard-focused window the whole
    time: your typing went to the same window. With step 4 of the setup, the focus
    assertion passes.
12. **Use the largest text.** In Settings › Accessibility › Display & Text Size ›
    Larger Text, turn on Larger Accessibility Sizes and drag to the largest size.
    Return to the narrow panel.
    *Expect* the status still visible above the map, cards readable, every target
    still at least a fingertip wide, and nothing scrolling sideways. Restore your
    text size afterwards.
13. **Listen with VoiceOver.** Turn on VoiceOver and swipe through one card.
    *Expect* each tile to read its workspace, app, position and state, for example
    "Workspace 3, Notes, 2 of 3, top right, focused". Two windows of one app read
    as two separate tiles.

## Report

On the pull request, record the details from **Record before you start** and, for
each step, pass or the label and map state you saw instead.
