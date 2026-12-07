# Rows Spaceman cannot address are view only

With **per-display workspaces** on, Spaceman prints the same numbers 1 to 10 for every display. As of Spaceman 0.3.9 its exact-target command, `ctl switch-target`, always means the main display’s workspace, and `ctl switch` means the focused display’s. No command names a numbered workspace on another display. So each display in the **workspace map** carries its own identity, two displays can each list a Workspace 1, and the Mac marks every row as one it can address or not. The paired iPad shows the others as **view only**.

When Spaceman gains a way to name a display, only the Mac’s rule for marking rows changes.

## Considered Options

- **Send `ctl switch N` when the row’s display already has focus.** A row would accept taps only while the Mac’s focus happened to sit on that display. `switch` also walks a workspace’s tiles on a repeat and can launch an app, which a tap on a row must never do.
- **Move focus to the display first, then switch.** Two commands, with no way to undo the first if the second fails, built on directional focus that depends on where windows sit.
- **Ask people to turn per-display workspaces off.** It is a Spaceman feature people choose. The map has to be right either way.
