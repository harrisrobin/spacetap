# Taps desk checklist

Run this by hand on the physical iPad over Wi-Fi before taps merge
(harrisrobin/spacetap#41). It checks what fixture and simulator tests cannot: real
taps reaching the real Spaceman, the Mac keyboard and lock screen, and the iPad's
narrowest window with the largest text.

**Simulator results do not count.** Neither do results from an iPhone. Every step
below must be seen on the physical iPad.

**Run it in the workspace mode your desk already uses.** Never turn Spaceman's
per-display workspaces setting on or off for this test: Spaceman moves windows when
it changes. Fixture tests cover the other mode.

**Never put a pairing invitation in a log, a screenshot or a shell argument.**
Pair only through the production QR code or the paste control. If the iPad is
already paired with this Mac, keep that pairing.

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version
- The Spaceman version (`spaceman --version`) and, for a local build, its commit
- The workspace mode: whether `spaceman config show --json` reports
  `"per_display_workspaces": true`, and how many displays are connected
- The commit under test (`git rev-parse HEAD`)
- Roughly how long a confirmed tap takes, from press to the panel's new marker
  (count seconds, or film the iPad and Mac together)

Taps on a display other than the main one, with per-display workspaces on, need a
Spaceman build that includes anomalyco/spaceman#909 (on Spaceman's `dev` branch,
in no release up to v0.3.10). With an older build, expect **Switch failed** or
**Switch unconfirmed** for those taps and nothing to move; record which you saw.

## Set up

1. Build and install the iPad app and build the Mac companion from that commit.
   Quit any other copy of the companion, then launch the freshly built one.
2. Confirm Spaceman is in automatic mode: `spaceman ctl status` reports
   `"mode":"automatic"`.
3. Give at least one hidden workspace two or more tiled windows, on each display
   if you have more than one.
4. On the Mac, put the keyboard focus in a text window, and close the companion's
   menu and **Workspace Map** window.

## Steps

Each step names the iPad status label and what the map shows. "Within one health
check" means within about 3 seconds. "At once" means as the reply arrives, without
waiting for a health check.

1. **Every display's cards match the Mac.** Open Space Tap beside another app and
   drag the divider to make it as narrow as it goes. Then open **Show Workspace
   Map** on the Mac, compare, and close it.
   *Expect* **MacBook · Ready**, and the same displays, workspaces, on-screen
   markers and apps on both. With per-display workspaces on, every display lists
   its own Workspace 1 to 10, each with its own **On screen** marker, and workspaces
   with no window there say **View only** (on the empty line, as plain text). With
   them off, nothing says **View only**.
2. **Tap a card's header.** Tap the header of a hidden workspace that has windows.
   *Expect* the header to light at once and every other target to wait for the
   answer, dimming only if it takes longer than 0.4 seconds. The Mac shows that workspace with its remembered focus. The panel
   moves **On screen** at once and stays **MacBook · Ready**.
3. **Tap a tile on a hidden workspace.** Tap one of two windows of the same app on
   a hidden workspace, if you have such a pair, or any tile on a hidden workspace.
   *Expect* that workspace to come on screen with that exact window focused, and
   the focused tile brighter at once. Status **MacBook · Ready**.
4. **Tap a tile on another display.** With more than one display, tap a tile on a
   display other than the one with keyboard focus.
   *Expect* that display to show the tile's workspace with that window focused,
   the other display to stay as it was, that tile brighter at once,
   and **MacBook · Ready**.
5. **Focus change on the Mac keyboard.** Move focus with Spaceman's focus shortcut.
   *Expect* the brighter tile to follow within one health check, and
   **MacBook · Ready** throughout.
6. **Keyboard switch, then Previous Workspace.** Switch workspaces with Spaceman's
   shortcut, then tap **Previous Workspace** in the top bar.
   *Expect* the Mac back on the workspace you left, the panel's marker following at
   once, and **MacBook · Ready**.
7. **Pause Spaceman.** Pause from Spaceman's menu.
   *Expect* **MacBook · Spaceman paused** within one health check, the map
   undimmed, and every header, tile, empty-line label and **Previous Workspace**
   disabled: tapping them does nothing on the Mac, and the status pulses. Resume, and *expect* **MacBook · Ready** and targets enabled.
8. **Lock the Mac.** Lock the screen, look at the iPad, then unlock.
   *Expect* **MacBook · Mac locked** with no map, so nothing to tap. After
   unlocking, the map returns and **MacBook · Ready** with it.
9. **View-only workspaces**, where your mode has them (per-display workspaces on,
   a numbered workspace with no windows). Tap its plain-text label on the empty
   line, or a view-only card's header.
   *Expect* nothing to happen and nothing to move on the Mac. It keeps its
   **View only** marking and the status stays **MacBook · Ready**.
10. **Narrowest panel, largest text, VoiceOver.** Set the largest accessibility text
    size and turn on VoiceOver, with the panel at its narrowest.
    *Expect* the status above the map, **Previous Workspace** in the top bar as an
    arrow of at least a fingertip's size that VoiceOver reads as “Previous
    Workspace” and that shows its title when held, card headers read as buttons,
    view-only workspaces read “View only” and as dimmed, each tile reads its
    workspace, app, position and state, and a crowded card's diagram reads as a
    button that opens its window list. Double-tap a card header: VoiceOver
    announces nothing for a confirmed tap.
11. **The companion stays in the background.** Throughout, watch the Mac's
    frontmost app.
    *Expect* the companion never to come to the front, the Mac's focus to
    change only as each tap asked, and **MacBook · Ready** after every
    confirmed tap.

## Outcome labels you may see

These replace **MacBook · Ready** for 5 seconds. Write down any you see, and when.

- **MacBook · Switch unconfirmed**: the Mac did not see the result within 2 seconds,
  or no answer reached the iPad within 4 seconds. Check the Mac: the switch may or
  may not have happened. The map shows what did at the next health check.
- **MacBook · Switch failed**: Spaceman refused the tap or reported an error for it.
- **MacBook · Target changed**: what you tapped had changed on the Mac. Nothing moved.
