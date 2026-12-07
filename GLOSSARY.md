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
