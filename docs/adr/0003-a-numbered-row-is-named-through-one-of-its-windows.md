# A numbered row is named through one of its windows

With **per-display workspaces** on, Spaceman prints the same numbers 1 to 10 for every display, and a number in a command means the focused display’s workspace. Since anomalyco/spaceman#909, `ctl switch-target N --window ID` shows workspace N of whichever display holds that window, then focuses it. So every display in the **workspace map** carries its own identity, two displays can each list a Workspace 1, and the Mac names a numbered row through a window on it: its focused tile, else the tile Spaceman remembers as its focus, else its first identified tile in reading order. A numbered row with no identified window is **view only**: its number alone would mean whichever display has focus. A tile is always named by its own window, in both modes. Named workspaces, and every row with per-display workspaces off, are named by their label.

## Considered Options

- **A bare number when the row’s display has focus.** Focus can move between the check and the command, and a Spaceman without #909 would switch the main display’s workspace instead.
- **`--slot`.** Slot numbers repeat across displays, and Spaceman prefers the focused display’s workspace for a slot.
- **A `--display` argument.** Asked for in anomalyco/spaceman#908 and not part of #909. It is what would end view only.

*Row* here means one workspace on one display, as the map's data names it. The paired iPad now draws it as a **workspace card** or a label on the **empty line**.
