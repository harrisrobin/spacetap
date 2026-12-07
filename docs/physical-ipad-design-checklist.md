# Design desk checklist

Run this by hand on the physical iPad over Wi-Fi before the card panel merges
(harrisrobin/spacetap#53). It checks what fixture and simulator tests cannot: the
panel's look against [the panel design](panel-design.md) on the real screen, the
feel of a real finger, the fades at their real speed, staying awake, and the
largest text with VoiceOver.

**Simulator results do not count.** Neither do results from an iPhone. Every step
below must be seen on the physical iPad.

**Run it in the workspace mode your desk already uses.** Never change a Spaceman
setting for this test: Spaceman moves windows when per-display workspaces change.
Pausing and resuming Spaceman from its own menu is fine.

**Never put a pairing invitation in a log, a screenshot or a shell argument.** If
the iPad is already paired with this Mac, keep that pairing.

## Record before you start

Note these on the pull request with the results:

- iPad model and iPadOS version
- Mac model and macOS version, and the displays connected (size and orientation)
- The Spaceman version (`spaceman --version`)
- The commit under test (`git rev-parse HEAD`)

Keep the three reference pictures open beside you: `docs/design/panel-wide.png`,
`panel-narrow.png` and `panel-states.png`.

## Set up

1. Build and install the iPad app and build the Mac companion from that commit.
   Quit any other copy of the companion, then launch the freshly built one.
2. Confirm Spaceman is in automatic mode: `spaceman ctl status` reports
   `"mode":"automatic"`.
3. Put the keyboard focus in a text window on the Mac, and close the companion's
   menu and **Workspace Map** window.
4. Leave the iPad's Auto-Lock at its usual setting, and note it (Settings ›
   Display & Brightness › Auto-Lock).

## Steps

Each step says what to look at and what to expect. Write down every difference
from the pictures, however small.

1. **Full screen against the wide picture.** Open Space Tap full screen in
   landscape.
   *Expect* the look of `panel-wide.png`: always dark, the status control at the
   top left with a mint dot, the Mac's name and **Ready**, **Previous** at the top
   right, the display groups side by side when more than one display is
   connected, each card in its display's shape at one scale, each tile where its
   window sits with the app's icon in the middle and its name under it, one mint
   outline per display, the focused tile brighter, and each display's other
   workspaces on one **Empty** line. Empty-line labels are capsules where the
   picture shows bare numbers; that difference is on purpose.
2. **Beside another app.** Open another app beside Space Tap and drag the divider
   to make Space Tap as narrow as it goes.
   *Expect* the look of the left half of `panel-narrow.png`: groups stacked, two
   cards to a row, icons without names, **Ready** without the Mac's name, and
   **Previous Workspace** as an arrow in a circle. Nothing is cut off, and the map
   scrolls only up and down.
3. **Slide Over.** Put Space Tap in Slide Over, where your iPad offers it.
   *Expect* the look of the right half of `panel-narrow.png`, as in step 2.
4. **Feel a tap.** Back at a comfortable width, tap a hidden workspace's card
   header, then a tile on another hidden workspace.
   *Expect* the target to light and shrink slightly the moment your finger lands,
   the switch on the Mac, and the panel's outline and focus moving with a short
   fade. Nothing else dims for a normal tap.
5. **Feel a slow tap.** Tap a tile on a workspace that takes the Mac a moment to
   show (a large app on another display works). Watch the rest of the panel.
   *Expect* your target to stay lit, and the rest of the map and **Previous** to
   fade back only if the answer takes longer than about 0.4 seconds, then return
   with the answer. Compare with the first frame of `panel-states.png`.
6. **A failed tap.** Do not cause one. If any tap during these steps ends
   **Switch failed**, look at the status control; otherwise note that you saw none.
   *Expect* **Switch failed** in red with a red dot for 5 seconds, as in the
   second frame of `panel-states.png`, and **Ready** after it.
7. **Watch a switch made on the Mac keyboard.** Keep the panel in view and switch
   workspaces with Spaceman's shortcut, then move focus with its focus shortcut.
   *Expect* the outline and the brighter tile to change with a short cross-fade.
   Nothing slides, grows or moves its place, and your eye is not pulled to it.
8. **Press while paused.** Pause Spaceman from its menu and wait for
   **Spaceman paused** in amber. Tap a card header, a tile and an empty-line label.
   *Expect* nothing to happen on the Mac, the map to stay undimmed, **Previous**
   dimmed, and the status control to pulse once for each press. Resume Spaceman.
9. **Mac locked.** Lock the Mac's screen.
   *Expect* the look of the last frame of `panel-states.png`: **Mac locked** with a
   grey dot, the lock, “The map comes back when you unlock.”, no map and no
   **Previous**. Unlock, and expect the map back with **Ready**.
10. **Stays awake.** With **Ready** and the map undimmed, leave the iPad untouched
    for longer than its Auto-Lock time.
    *Expect* the screen to stay on.
11. **Sleeps normally otherwise.** Lock the Mac and leave the iPad untouched for
    longer than its Auto-Lock time; then, with the Mac unlocked, switch the iPad
    to another app full screen and do the same.
    *Expect* the iPad to dim and lock as usual both times.
12. **Largest text.** In Settings › Accessibility › Display & Text Size › Larger
    Text, turn on Larger Accessibility Sizes and drag to the largest size. Return
    to Space Tap at its narrowest.
    *Expect* the workspace labels larger, tile names hidden, “On screen” as a mint
    dot, **Previous** as the arrow alone, every target still at least a fingertip
    wide, and nothing overlapping. Restore your text size afterwards.
13. **VoiceOver.** Turn on VoiceOver and swipe through one display.
    *Expect* the display's name read as a heading, each card's header as a button
    with its markers (“Workspace 4, On screen”), each tile with its workspace, app,
    position and state, then “Empty” and the empty line's labels. A crowded card's
    diagram reads as a button that opens its window list. The status reads as
    before, for example “MacBook · Ready”.
14. **Reduce Motion.** Turn on Settings › Accessibility › Motion › Reduce Motion
    and repeat step 4.
    *Expect* nothing to shrink or move; the same changes happen as fades. Turn
    Reduce Motion off again.

## Report

On the pull request, write for each step: as expected, or what you saw instead.
Add a photo of the panel full screen and at its narrowest beside the matching
reference picture. Agents never fill in this checklist's results.
