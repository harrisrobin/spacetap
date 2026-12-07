# Space Tap

Space Tap shows how workspaces and their tiled windows are arranged on a Mac.

## Language

**Workspace map**

The arrangement of workspaces by display, including which workspace is on screen on each display and where tiled windows sit within each known layout.

**Window unavailable**

A tile whose position is known but whose current window Spaceman cannot identify. The **workspace map** keeps that tile in place and labels it “Window unavailable.”

**Workspace state stale**

The companion’s last successful observation of Spaceman’s workspace state is too old to rely on. Spaceman can still answer a question about its tiling mode while workspace state is stale.

**Workspace map unavailable**

The paired iPad's status when Spaceman's workspace state is current but the Mac cannot supply a **live map**: its first map read of a watch failed, or its last successful read is 6 seconds old. Any map still in view is dimmed.

**Pairing invitation**

A short-lived invitation from a particular Mac that one iPad can redeem once to establish a pairing. The iPad can then reconnect to that Mac without a new invitation.

**Captured map**

A **workspace map** read once at a known time and shown unchanged until someone asks for another. The Mac companion’s map window shows a captured map.

**Live map**

A **workspace map** that follows the Mac on its own while someone is watching it. The paired iPad shows a live map.

**Ready**

The paired iPad’s healthiest status. The Mac is answering, its view of Spaceman is current with automatic tiling confirmed, its last **live map** read is under 6 seconds old, and the iPad holds that map from the companion’s current session.

**Mac locked**

The Mac’s screen is locked or another user’s session is active. The **live map** stays hidden, and both devices forget it, until the Mac confirms the session is back and sends the map again.

**Per-display workspaces**

A Spaceman setting that gives every display its own workspaces 1 to 10, so a workspace number names a workspace only together with its display. With the setting off, each numbered workspace belongs to one display. A named workspace belongs to one display either way.

**Tap**

A request from the paired iPad to change what the Mac shows: select a workspace, select one tile, or return to the **previous workspace**. The Mac passes a tap to Spaceman at most once.

**Confirmed tap**

A **tap** whose result the Mac has seen in Spaceman’s own state: the workspace is on screen on its display and, for a tile, that tile has focus. For the **previous workspace**, a different workspace is on screen on some display, or focus sits in a different workspace than just before. Spaceman accepting the request is not confirmation.

**Switch unconfirmed**

The paired iPad’s status when a **tap** ended without confirmation: the Mac did not see the result in time, or no answer reached the iPad. The switch may or may not have happened. The tap is never sent again, and the **live map** shows what the Mac actually did.

**Switch failed**

The paired iPad’s status when Spaceman refused a **tap** or reported an error for it.

**Target changed**

The paired iPad’s status when the workspace or tile that was tapped was no longer what the iPad showed. Nothing is passed to Spaceman.

**Previous workspace**

The workspace that had focus before the current one, by Spaceman’s own history, so switches made with the Mac keyboard count.

**View only**

A workspace on the **live map** that accepts no **tap**, because the Mac cannot name it exactly. With **per-display workspaces** on, a numbered workspace with no identified window is view only: its number alone would mean whichever display has focus.

**Workspace card**

A workspace drawn on the paired iPad as a card: its label, its markers, and its tiles at their real positions on a miniature of its display. A workspace gets a card when it has tiles, is on screen, or its tile details are unavailable.

**Empty line**

The labels of a display’s workspaces that have no tiled windows and are not on screen, listed below that display’s **workspace cards**.
