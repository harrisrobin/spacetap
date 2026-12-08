# A move names its window, takes no focus, and starts in the owner’s Spaceman fork

A **move** needs Spaceman to move a window that is not focused, perhaps on a hidden workspace or another display, without taking keyboard focus. Spaceman’s own switcher does all of that except leave focus alone, and no command reaches it. Upstream takes issues, not pull requests. So the command is built in the owner’s fork, proven on the owner’s desk, and then described upstream in an issue: `ctl move-window --window <id> <workspace> [--display <id>] [--follow]`. The companion asks the installed Spaceman once per start whether it has the command, and tiles do not lift without it. A move is confirmed as a **tap** is ([0002](0002-a-tap-is-confirmed-by-what-the-mac-observes.md)): sent once, then the Mac reads Spaceman’s state until that window, by its identity, is in the target workspace or 2 seconds pass. Undo is a second move of the same window to the workspace it came from, offered for 8 seconds.

## Considered Options

- **Focus the window, then use the commands that exist.** `ctl focus` and `ctl move` act on the focused window. Every move would switch the Mac’s workspace and take the keyboard, the opposite of tidying something out of sight.
- **Ask upstream first and wait.** The owner chose to build first: a working change makes a better issue, and the desk gets moves now. The cost is running a fork until upstream ships the command.
- **Show the move at once and correct it later.** The panel would claim moves that did not happen. The map redraws when the Mac has seen the window in its new workspace.
- **Undo as a return to the old layout.** Spaceman has no command that places a window in a layout. Undo returns the window to its workspace, and Spaceman chooses the spot.

## Amended: the command is learned from every status check

The companion does not ask once per Spaceman start. Spaceman lists `"capabilities"` in every `ctl status`, which the companion already reads at each 3-second check, so it takes `move-window` from there: no extra process, and a restart into a build with or without the command is noticed at the next check. A change in what Spaceman lists is a new map version, so tiles start or stop lifting within one check. An older Spaceman has no `capabilities` key, which reads as none.

Undo is honoured by the Mac for 9 seconds from the move's confirmation rather than 8, and an Undo counts as in time when it reaches the Mac, not when its turn in the tap queue comes. The panel's 8 seconds start when the reply arrives, after the Mac's start, so the Mac's must outlast them.
