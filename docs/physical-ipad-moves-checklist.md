# Moving windows desk checklist

Run this by hand on the physical iPad over Wi-Fi before moving windows is
called done (harrisrobin/spacetap#70). It checks what fixture and simulator
tests cannot: the fork's `ctl move-window` against real windows, the Mac
keeping its keyboard focus and the workspaces it shows, the system drag and
menu under a real finger, and the look against the reference pictures.

**Simulator results do not count.** Every step below must be seen on the
physical iPad and the Mac. Agents write this checklist and never claim its result.

**Never put a pairing invitation, a window id, a display id or a window title
in a log, a screenshot you share or a shell argument.**

## Record before you start

Note these on the pull request or issue with the results:

- iPad model and iPadOS version
- Mac model and macOS version, and how many displays are connected
- Spaceman version and fork commit (`/Applications/Spaceman.app/Contents/MacOS/spaceman --version`)
- Whether **per-display workspaces** is on (`spaceman config show --json`, `per_display_workspaces`)
- The commit under test (`git rev-parse HEAD`)

## Set up

1. Install the fork's Spaceman build. Check that `spaceman ctl status` lists
   `"capabilities": ["move-window", "switch-target-display"]`.
2. Build and launch the companion and install the iPad app from the commit
   under test. Open Space Tap full screen and wait for **MacBook · Ready**.
3. Arrange the desk: on the main display, workspace 1 on screen with two
   windows, a hidden workspace with at least one window, and at least one empty
   numbered workspace. On the second display, at least one empty numbered
   workspace too.
4. Click into a text field on the Mac and leave the insertion point there, so a
   change in keyboard focus is easy to see.

## Moves

1. **A quick touch is still a tap.** Touch a tile on a hidden workspace briefly.
   *Expect* the Mac to switch to it and focus that window, exactly as before.
   Go back to the workspace with the text field and click into it again.
2. **Hold without dragging.** Hold a tile on a hidden workspace still.
   *Expect* the tile to lift and a system menu, **Move to**, with every workspace
   grouped by display, named ones as “2 Research”, the tile's own workspace
   dimmed. Dismiss it: *expect* nothing sent, and no switch on the Mac.
3. **Drag a hidden window to another card.** Hold the same tile and drag it
   over another workspace's card, then let go.
   *Expect* while held: the tile larger with a deep shadow, a dashed outline in
   its old place, the other tiles and headers faded, the card under the finger
   dark green with a mint ring and **Move here**, empty numbers drawn as chips.
   Compare with `docs/design/console/move-drag.png`.
   *Expect* after letting go: the tile back in its old place, lit as pending,
   then within about a second the window in its new card and “Moved App to N”
   with **Undo** in the middle of the top bar. Compare with
   `docs/design/console/move-done.png`.
   *Expect on the Mac:* no workspace switched on either display, the pointer
   where it was, and the insertion point still in the text field. Typing still
   goes there.
4. **Undo.** Within 8 seconds, press **Undo**.
   *Expect* the capsule to go at once and the window back in the workspace it
   came from (Spaceman picks the spot, so its place in the layout may differ).
   The Mac's focus and screens stay as they were.
5. **Undo expires.** Move another window, then wait.
   *Expect* the capsule to leave after 8 seconds, with no Undo left.
6. **A drop on an empty number, main display.** Drag a tile onto an empty
   number on the main display's empty line.
   *Expect* the chip under the finger to turn mint, then the window to start
   that workspace: a new card appears for it, and the number leaves the empty line.
7. **A drag to the other display.** Drag a tile from the main display onto a
   card of the second display, then one onto an empty number of the second display.
   *Expect* each window to land on the second display's workspace, without either
   display switching and with the text field keeping the keyboard.
8. **A drop nowhere.** Drag a tile and let go over the gap between groups, or
   over its own card.
   *Expect* the tile to fly back to its place and nothing to be sent: no capsule,
   no status words.
9. **Scrolling while held.** Beside another app, so the map scrolls, drag a
   tile to the bottom edge of the map.
   *Expect* the map to scroll while the finger is within about 60 points of the
   edge, and to stop when it moves away.
10. **Narrow.** Still beside another app, move a window.
    *Expect* the capsule centred just below the top bar.
11. **An empty workspace takes a tap.** With per-display workspaces on, touch
    an empty number on the second display's empty line.
    *Expect* it to be a button now, and the second display to switch to that
    workspace (this one does take keyboard focus, as every switch does).
12. **VoiceOver.** Turn VoiceOver on. Focus a tile and open the actions rotor.
    *Expect* **Move to**. Choose it: *expect* a sheet of every other workspace by
    display. Pick one: *expect* the window to move and VoiceOver to say
    “Moved App to N”. Then focus the capsule and activate **Undo move**.
13. **When nothing lifts.** Pause Spaceman. *Expect* tiles not to lift and no
    **Move to** in the actions rotor. Resume it.
14. **An older Spaceman.** If you can, run a Spaceman without `move-window`.
    *Expect* tiles not to lift and no menu on hold, while taps work as before,
    and empty workspaces on the second display to stay **view only**.
15. **Outcomes.** Disconnect the second display right after dropping a tile on
    it, if you can do it in time. *Expect* “Move failed” in red or “Move
    unconfirmed” in amber in the status control for 5 seconds, and the map to
    show where the window really is.
16. **A crowded card.** Put Space Tap beside another app so a card with many
    windows becomes crowded (its tiles too small to touch; the diagram opens a
    list of its windows). Open that list.
    *Expect* its window rows first, each still a one-touch switch, then one
    **Move to** section with a submenu per window. Move one window from there:
    *expect* it to move like a drop. The owner chose this layout over a submenu
    on each row (finding 8 in the review of pull request 78); say here if it does not feel right.

## Looks

Put a photo of the panel in flight and after a drop beside the two reference
pictures and note every difference. The two-pane console in the lower half of
the pictures is stage 4 and is not part of this check.
