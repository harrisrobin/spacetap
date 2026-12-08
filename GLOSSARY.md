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

A workspace on the **live map** that accepts no **tap**, because the Mac cannot name it exactly. With **per-display workspaces** on, a numbered workspace with no identified window is view only: its number alone would mean whichever display has focus. A Spaceman that can name a display (`switch-target N --display`) ends that: the Mac then names such a workspace by its display, and it takes taps and drops like any other.

**Workspace card**

A workspace drawn on the paired iPad as a card: its label, its markers, and its tiles at their real positions on a miniature of its display. A workspace gets a card when it has tiles, is on screen, or its tile details are unavailable.

**Empty line**

The labels of a display’s workspaces that have no tiled windows and are not on screen, listed below that display’s **workspace cards**.

**Agent**

A program working on its own in a terminal on the Mac, such as a coding assistant, that a **source** reports to the Mac companion. The paired iPad lists agents under the **live map**.

**Agent state**

What an **agent** last reported about itself: working, waiting, failed or done. A waiting agent needs its owner: a permission, an answer or a login. An agent that reports nothing has no state.

**Source**

Whatever tells the Mac companion about **agents**: a terminal that reports the programs in its panes, or an agent reporting itself. The companion never guesses an **agent state** from what is on a screen.

**Agent console**

The list of **agents** under the **live map** on the paired iPad: a card at 900 points and wider, one bar that opens a sheet otherwise. It is absent when the Mac reports no agents.

**Group**

The first half of an **agent**’s name as the console shows it, “group · name”. For an agent in Rex it is the session’s label.

**Mark**

What a tile on the **live map** carries for the **agents** its window shows: the most urgent **agent state** among them, waiting, then failed, then done, and how many are in it. Working and no state mark nothing.

**Not updating**

The **agent console**’s summary when the Mac has not heard from its **source** for 6 seconds, or the iPad from the Mac. The console dims, its rows stop being buttons and the **marks** leave the tiles. After 30 seconds without the source the console leaves the panel until the source answers again.

**Jump**

A **tap** on an **agent**. The Mac shows the window the agent lives in, and its **source** brings the agent to the front inside it.

**Workspace name**

A name the owner gives a workspace from the paired iPad, shown beside its label. The Mac keeps it. A name never identifies a workspace: a **tap** or a **move** still goes by display and label.

**Window title**

What a window calls itself, such as the name of a page or a document. The **workspace map** carries a title only for an app with two or more windows on it, and only while the owner has turned titles on in the Mac companion.

**Move**

A request from the paired iPad to put one tiled window in another workspace. The Mac passes a move to Spaceman at most once and reports “Moved” only after seeing the window there. A move switches no workspace and takes no keyboard focus.

**Last lines**

The most recent lines of text on an **agent**’s terminal, shown on the paired iPad for the one agent the owner selected. They leave the Mac only while the owner has turned them on in the Mac companion, and neither device keeps them.

**Already answered**

The paired iPad's status for 5 seconds when the owner answered an **ask** that was already gone: answered at the terminal, withdrawn, or past its 120 seconds. Nothing reaches the agent.

**Ask**

A permission request from an **agent** that the owner can allow or deny from the paired iPad. The terminal’s own prompt stays in charge: whichever answers first wins, and an ask nobody answers on the iPad is still a prompt at the terminal.
