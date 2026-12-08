# Window titles are read through Accessibility, only when the owner turns them on

Two windows of one app look the same on the **workspace map**. Spaceman leaves titles out of everything it prints, so the Mac companion reads them itself. With “Show window titles on the iPad” on and the Accessibility permission granted, it asks each app that has two or more windows on the map for its windows’ titles, and nothing else. It links a title to its tile with the same private window-number call Spaceman uses (`_AXUIElementGetWindow`), looked up at run time so that a missing symbol only turns titles off. Titles are never stored or logged and ride the map as an optional field. This is the companion’s first permission, and it is optional: off, the companion makes no Accessibility call. macOS ties the grant to the build’s signature, so a local build needs a development signature for the grant to outlast a rebuild.

## Considered Options

- **No titles.** The companion stays free of permissions and nothing a window says about itself leaves the Mac. The owner chose titles: telling two browser windows apart is the point.
- **Titles only for the terminal that holds agents.** Enough to put a mark on the right terminal window. The same permission for less.
- **The window list’s names.** `CGWindowListCopyWindowInfo` returns names only with the Screen Recording permission, a wider grant than a title needs.
- **Asking Spaceman for titles.** A tiling manager has no use for them, and it leaves them out on purpose.
