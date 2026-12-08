# An agent’s state comes from a source that reports it, and a mark covers the window that shows it

The panel shows which **agents** need their owner. The Mac companion learns that only from a **source**: a terminal that reports the program in each of its panes (Rex is the first), or an agent reporting itself through the `spacetap` command. It never reads a terminal’s screen to decide an **agent state**. Sources sit behind one seam (list the agents, report changes, jump to one, read its **last lines**), so nothing above the seam knows which terminal answered. A source names the process that shows its agents, and the Mac marks that process’s tiles with the most urgent state among them. Rex shows every session in one Mac window and does not say which session that window is showing, so without **window titles** one mark covers the whole window and the list under the map names the agents. The iPad never receives a process or window id: the Mac puts the mark on the tile.

## Considered Options

- **Reading the screen.** Looking for a prompt or a spinner in each pane’s text works with any program and needs no cooperation. It is a guess that breaks whenever a program changes its wording, and it means reading every terminal all the time. Screen text is read only for **last lines**, for one agent, when the owner has turned them on.
- **A tile per agent on the map.** The first mock-ups drew one. A terminal multiplexer is one window however many agents it holds, so the map cannot place them. They are listed instead.
- **Building on one terminal directly.** Rex is a closed product with no public issue tracker, and its command line may change. The seam keeps that risk in one place and lets a second source exist.
