# The panel's look and feel

How the iPad panel looks, lays itself out and moves. What a **tap** does and what each status means is in [the plan](native-ipad-workspace-panel-plan.md). This page is the visual target: every change to the panel is checked against these pictures.

![The panel full screen: workspace cards for two displays side by side, one card per display outlined in mint](design/panel-wide.png)

![The panel beside another app at 375 points and in Slide Over at 320 points: the same cards, two per row, icons without names](design/panel-narrow.png)

![Four states: a slow tap with the rest dimmed, Switch failed, Spaceman paused, and Mac locked](design/panel-states.png)

The pictures come from a web prototype, so they fix layout, colour and motion. The native panel uses the system font and system controls and tunes the last of the feel on a real iPad. [Pictures of the built panel](#the-built-panel), drawn from test fixtures, are at the end of this page.

The agent console, names, titles and moving a tile were designed later, from a second prototype. Their pictures sit with their sections: [Agent console](#agent-console), [Names and titles](#names-and-titles), [Moving a tile](#moving-a-tile) and [Last lines and asks](#last-lines-and-asks). Until one of them is built, its section is the target and not a description.

## What it is for

The panel sits beside a Mac all day. Its owner glances at it while typing and reaches over to tap. Four rules follow, and they settle any question this page leaves open.

1. **One signal says what is on screen.** A mint outline, once per display. Nothing else uses mint as an outline. The one exception is the card a held tile would land on, and only while the tile is held.
2. **The panel is the desk in miniature.** A card has the shape of its display, and a tile sits where its window sits.
3. **Nothing moves unless the desk changed.** Card sizes are fixed for a panel width. Cards never reorder, resize or scroll on their own.
4. **Quiet while everything is fine.** Colour and movement appear only when something needs the owner.

## Structure

- **Top bar.** The status control at the leading edge and **Previous Workspace** at the trailing edge. No title. The bar stays put while the map scrolls.
- **A group per display,** in the Mac's order. Its heading is a small outline in the display's shape, then the display's name.
- **Workspace cards,** in the Mac's order. A workspace gets a card when it has tiles, is on screen, or its tile details are unavailable. A card is a 44 point header over a diagram. The header shows the workspace's label and its markers and is the target that selects the workspace. The diagram is the display in miniature, and each tile in it is the target that selects that window.
- **The empty line,** below a display's cards: the word “Empty”, then the labels of its workspaces with no tiled windows that are not on screen. A label that accepts taps is a button. A **view only** label is plain text.
- **The agent console,** below the map whenever the Mac reports **agents**: a card at 900 points and wider, one bar otherwise. The map ends where it begins.

## Colour

The panel is always dark, whatever the iPad's appearance setting. All text meets a contrast of 4.5 to 1 against the surface it sits on.

| Token | Value | Used for |
| --- | --- | --- |
| background | `#0A0F10` | the panel |
| card | `#131A1C` | a workspace card |
| hairline | white at 7% | a card's 1 point edge |
| tile | `#20292C` | a tile, the Previous Workspace button, an empty-line button |
| tile pressed | `#2A363A` | a tile or button under a finger |
| on-screen card | `#101D1A` | the card of a workspace that is on screen |
| on-screen tile | `#243C36` | its tiles |
| focused tile | `#31554A` with a 1.5 point inner ring of mint at 55% | the tile with keyboard focus |
| pending tile | `#2D5248` with a 1.5 point inner ring of mint at 35% | a tile whose tap awaits its answer |
| pending header | mint at 16% | a card header or empty-line button whose tap awaits its answer. On a card header it is an inset shape, not the whole target: as far from the card's top as from its sides, lined up with the tiles' outer edges, 3 points (a tile gap) above the tiles, with the card's corner radius minus that gap (11.5 points and a 4.5 point radius at regular and wide widths, 9.5 and 4.5 at compact). A pressed header's white at 7% takes the same shape. |
| mint | `#8EE4C3` | the on-screen outline (2 points) and marker, the Ready dot |
| amber | `#F3C26B` | a status that needs attention |
| red | `#FF8177` | a failed switch |
| text | `#F1F5F4` | labels, numbers, the focused tile's name |
| secondary text | `#ECF5F3` at 62% | display names, tile names and initials, the Mac's name; at 80% on an on-screen or pending tile |
| tertiary text | `#ECF5F3` at 50% | the empty line, “View only”, “Empty” |
| glyph | `#ECF5F3` at 34% | the display-shape outline, dashed placeholders, the lock |
| status surface | white at 4.5% | the status control |

With Increase Contrast on: the hairline is white at 22%, secondary text 80% (86% on an on-screen tile), tertiary text 66%, and the on-screen outline 3 points.

Tertiary text sits only on the background, a card or the on-screen card, where it reaches 4.8 to 1; it never sits on a tile. A focused tile's name and initial are in the text colour.

## Type

The system font throughout, sized through text styles so it follows the owner's text size.

- **Workspace label:** 22 point bold, rounded design, tabular digits. The header is 44 points, or the label's line height plus 16 when that is taller. The label, name and markers sit on the middle of the header's pending shape, at rest too, so the shape frames them evenly when it shows; that is half the card's padding below the header's own middle: 5 points at regular and wide widths, 4 at compact.
- **On screen, View only:** 12 point semibold.
- **Tile name:** 11 point medium, one line, cut at the end.
- **Display name:** 14 point semibold.
- **Status, Previous:** 15 point, medium for the status and semibold for the button.
- **Empty line:** 13 point, labels semibold rounded.

## Layout

The layout reads the panel's own width, never the size class, so it is right in Split View, Slide Over and a resized window.

```text
W = the panel's width
compact:  W < 500        regular: 500 <= W < 900        wide: W >= 900 with more than one display

margin m      16 compact, otherwise 24
card padding p 8 compact, otherwise 10
card gap g    10 compact, otherwise 12
corner radius 14 compact, otherwise 16, continuous; a tile's radius is the card's less p, plus 1
content C = W - 2m

every display d has a size (w, h) from the Mac
columns(d) = 3 when w >= h, otherwise 2
widest = the largest w

one scale s for every display:
  wide:       s = (C - sum over d of [columns(d) * 2p + (columns(d) - 1) * g] - (displays - 1) * 40)
                  / sum over d of [columns(d) * w]
  otherwise:  k = 2 compact, 3 regular
              s = ((C - (k - 1) * g) / k - 2p) / widest
  s = min(s, 250 / widest)

diagram(d) = max(94, floor(s * w)) by max(94, round(s * h))
card(d)    = diagram width + 2p   by   44 + diagram height + p
tile       = its frame times the diagram, inset 1.5 on every side
```

- **Wide:** groups sit side by side, 40 points apart, tops aligned. Group *d* is `columns(d)` cards wide. If the widest diagram would be under 150 points, or the 94 point floor on a small display would push the groups past the panel's edge, use the stacked layout instead. At 900 points a 2560 by 1410 display beside a 1440 by 2530 one stacks for that reason; from 904 points they sit side by side.
- **Otherwise:** groups stack, 26 points apart, and cards wrap within the content width. One display at any width uses this layout with `k = 3` from 500 points up.
- **The 94 point floor** leaves room for two rows and two columns of 44 point targets. It can make a small card a little squarer than its display.
- **A display with no size** is drawn at 16 to 10 and as wide as the widest display. A display's shape is clamped between 2.4 to 1 and 1 to 2.2.
- **The map scrolls vertically** when the cards do not fit, and never sideways.

At 1194 points wide with a 2560 by 1410 display and a 1440 by 2530 display, the diagrams come to about 235 by 130 and 132 by 232. At 375 points they come to about 150 by 94 and 94 by 149.

## Tiles

- **Icon:** centred. Its side is the smaller tile side times 0.42 when a name shows and 0.56 when it does not, kept between 28 and 54 points.
- **Name:** below the icon, only at regular and wide widths and only on a tile at least 66 by 74 points. Compact widths show icons alone.
- **No icon yet:** the app's initial, 17 point semibold, secondary text.
- **Window unavailable:** a dashed outline in the glyph colour, no icon, not a target.
- **Crowded card:** when any tile of a card would be under 44 points on a side at the current size, no tile on that card is a target. The whole diagram is one target that opens a list of the card's windows in reading order: icon, app name and position. Choosing one is the same tap as its tile.

## Markers and special cases

- **On screen:** the 2 point mint outline, the on-screen card and tile colours, and “On screen” in mint at the header's trailing edge. On a card under 132 points wide the words become an 8 point mint dot.
- **Keyboard focus:** the focused tile colour and ring, and its name in full white. Only when the Mac identified the focused window.
- **Fullscreen Layout:** a small expand symbol after the label, in secondary text.
- **View only:** no press feedback. On a card at least 132 points wide that is not on screen, “View only” at the header's trailing edge in tertiary text.
- **Tile details unavailable:** a card with a dashed outline in place of its tiles. At regular and wide widths the words sit in the middle in tertiary text. At compact widths VoiceOver still says them.
- **On screen with no tiles:** a card with “Empty” in the middle in tertiary text.
- **Empty-line button:** the label on a tile-coloured capsule at least 30 points tall and 32 wide, centred in a target of at least 44 by 44 points. Targets sit side by side and wrap at the group's width. A view-only label has no capsule. The reference pictures show bare numbers here; the built panel keeps the capsule so a label reads as a button.

## Top bar

- **Status control:** a capsule 44 points tall on the status surface: an 8 point dot with a soft halo, the Mac's name in secondary text, a separator, then the status words. Compact widths drop the Mac's name. The dot and words take the status's tone. A long status wraps onto more lines and the capsule grows, so no word is cut off. While connecting the words are “Connecting…”; VoiceOver reads the whole status as before, “Connecting to MacBook…”.

| Tone | Dot and words | Statuses |
| --- | --- | --- |
| ready | mint dot, words in text colour | Ready |
| attention | amber | Spaceman paused and every other reported mode, Switch unconfirmed, Target changed, Mac not responding, workspace state stale or unavailable, Workspace map unavailable, tiling mode unknown, Local Network access denied |
| failure | red | Switch failed |
| inactive | glyph-colour dot, secondary words | Mac locked, Connecting…, Checking Spaceman…, Workspace state current |

- **Previous Workspace:** a tile-coloured capsule 44 points tall with a return arrow and “Previous”. Compact widths and accessibility text sizes show the arrow alone in a 44 point circle. VoiceOver says “Previous Workspace” either way, and holding it shows the title. When taps cannot work it shows at 40%; while another tap is pending it looks unchanged until the 400 ms dim.
- **Mac locked:** no map and no Previous Workspace. A lock in the glyph colour, “Mac locked”, and “The map comes back when you unlock.” in the middle.
- **Pairing and errors:** the same background, type and capsule buttons. While a paired panel has no map and is not locked, the status words also sit in the middle in secondary text.

## Motion

Motion confirms a touch or softens a change. It never delays a tap or a status.

| Moment | What happens |
| --- | --- |
| A finger lands on a target | It shrinks to 97% and takes its pressed colour in 120 ms, on touch down. On release it returns in 160 ms. |
| A tap awaits its answer | The target keeps its pending colour. Every other target refuses presses at once and looks unchanged. If no answer comes within 400 ms, the others and Previous Workspace fade to 45% over 200 ms, and fade back when the answer arrives. |
| The map changes: a confirmed tap, or a switch on the Mac keyboard | The outline, card and tile colours, markers and focus ring cross-fade in 180 ms. Nothing travels. |
| The status changes | The dot and words cross-fade in 200 ms. |
| A press on a target while the status is not Ready | The status control pulses once: up to 105% and brighter, and back, in 220 ms. Nothing is sent. A press while a tap is pending is refused without a pulse. |
| Doubt about the map's accuracy | The map fades to 35% in 300 ms and back when trusted. |
| A card appears or goes, or tiles change place | A spring of about 300 ms with no bounce. A new card fades in from 96%. A press never lands on something that moved. |
| The map appears after being hidden | Cards fade in and rise 8 points, 35 ms apart, done within 450 ms. Taps work throughout. |

Movement uses a strong ease-out, cubic Bézier (0.23, 1, 0.32, 1). Colour and opacity use the standard ease.

With Reduce Motion on there is no shrinking, rising, pulsing or travelling. The same changes happen as fades of the same length.

## Staying awake

While the panel is the active scene and shows an undimmed map, the iPad does not auto-lock. A dimmed or hidden map, or leaving the foreground, restores normal auto-lock.

## Agent console

![The panel full screen with five agents listed under the map, one of them waiting, and an amber mark on the window that holds them](design/console/console-wide.png)

![At 375 points: the console as one bar, and the sheet it opens](design/console/console-narrow.png)

The console lists the Mac's **agents**. It is absent when there are none, and the map takes the whole panel.

- **Wide** (the panel is 900 points or wider, with any number of displays): a card pinned to the bottom, inset by the margin and 16 points above the bottom edge. The map ends 12 points above it. The card has 6 points of padding at its sides and bottom, and its header and rows have 10 points inside them.
- **Header:** 44 points. “Agents” at 14 point semibold in secondary text. Opposite it the summary at 12 point semibold: the counts that are not zero, in the order waiting, failed, done, each in its state's colour, with a middle dot between them (“1 waiting · 1 done”). When all three are zero, the number of agents in tertiary text (“5 agents”).
- **Rows:** 46 points tall with a 12 point radius, 2 points apart, in two equal columns 8 points apart. Rows fill the first column and then the second. Each column holds half the agents, rounded up, and at most 5. With more than 10 agents the rows scroll.
- **A row:** an 8 point dot, 10 points, then the group at 14 point semibold in the text colour, a middle dot and the name at 14 point medium in tertiary text, the message at 12.5 points on one line cut at the end, and the age at 12 points with tabular digits in tertiary text: “now” under a minute, then “4m”, “2h”, “3d”. A waiting, failed or done row puts its state's word ahead of the message (“Waiting · Wants to run a command”), and a row with no message shows its state's word alone, so colour is never the only signal. The reference pictures predate this.
- **Narrow** (under 900 points, and at accessibility text sizes at any width): one bar 52 points tall with a 16 point radius, inset by the margin and 12 points above the bottom edge. It shows the most urgent state's dot and count in that state's colour, the number of agents in secondary text, and an up chevron. It opens a system sheet with the same rows in one column. The picture shows the sheet with an **ask**, which arrives with answers.
- **A row is a button** when its agent has a tile that takes taps. A tap is a **jump**, with the press feedback and the pending look of a tile.

| State | Dot | Message |
| --- | --- | --- |
| working, or none | text colour at 20% | secondary text |
| waiting | amber, with a 4 point halo of amber at 16% | amber |
| failed | red, with a 4 point halo of red at 16% | red |
| done | text colour | secondary text |

**Marks on tiles.** A tile whose window shows agents takes the most urgent state among them: waiting, then failed, then done. Working and none draw nothing.

- Waiting and failed: a 1.5 point ring inside the tile in the state's colour at 75%. On the focused tile it takes the place of the focus ring, and the focused colour and white name still show focus. Done has no ring.
- Under the tile's name, a 6 point dot and the count and state at 10.5 point semibold in the state's colour: “1 waiting”, “2 failed”, “1 done”.
- A tile that shows no name gets an 8 point dot instead, 7 points in from its top trailing corner. Failed's is a diamond, a 6 point square turned 45 degrees on the dot's centre, about 8.5 points across, because waiting and failed both ring the tile and a dot alone would tell them apart only by colour. Done's dot has no ring of its own, so it reads apart from waiting, except on a focused or pending tile, whose focus or pending ring it shares. The reference pictures predate the diamond.

**Not updating.** When the Mac has heard nothing from a source for 6 seconds, the console fades to 45%, its summary reads “Not updating” in amber, its rows stop being buttons and the marks leave the tiles. When the source has stayed silent for 30 seconds, every restart failing, the Mac counts it as gone and the console leaves the panel, as with no source. It comes back when the source answers again.

**Motion.** A state change cross-fades its dot, message and mark in 200 ms. Rows never reorder. A new row fades in over 200 ms and a row that leaves fades out. Nothing travels.

## Names and titles

![Titles turned on: each window of an app with two or more windows shows its own title](design/console/window-titles.png)

- **Workspace name:** after the label in a card's header, 13 point semibold in secondary text (12 point at compact widths), on one line. When the header runs out of room the name is cut at the end, before “On screen” becomes a dot. The empty line shows labels only.
- **Naming:** holding a card's header for half a second opens a system alert titled with the workspace (“Workspace 2”), a text field holding the current name, Save, Cancel, and Remove Name when there is one. A quick touch still selects the workspace.
- **Window title:** takes the place of the app's name under the icon, wherever a name would show. 11.5 point semibold, centred, with 7 points clear on each side. Up to 2 lines on a tile at least 96 points tall, otherwise 1, cut at the end. A window with no title keeps its app's name. Only an app with two or more windows on the map shows titles.

## Moving a tile

![A tile held over another card: its old place dashed, the other tiles dimmed, the card under it ringed in mint and marked “Move here”, and empty numbers shown as chips](design/console/move-drag.png)

![After the drop: the window in its new card, and “Moved Safari to 4” with Undo in the top bar](design/console/move-done.png)

These two pictures show the console with a detail pane, which comes later than moving. [Pictures of the built move](#the-built-panel) are with the rest of the built panel.

- **Lift:** the system drag. A tile lifts after the system's hold, or at once with a pointer, and a quick touch is still a **tap**. A **window unavailable** tile does not lift. Nothing lifts while the status is not **Ready**, or when the Mac's Spaceman cannot move a window by name.
- **In flight:** the lifted tile is at 106% on the pressed tile colour, with a shadow of black at 60%, 22 points down and 44 points soft, and a 1 point edge of white at 14%. Its old place keeps a 1.5 point dashed outline of white at 20%. Every other tile is at 55% and every card header at 75%.
- **Where it can land:** any other workspace's card, and any label on an empty line. While a tile is held, empty-line labels show as chips with a 10 point radius on white at 6%.
- **Under the finger:** a card takes `#0F211C`, a 2 point mint ring, “Move here” in mint where “On screen” sits, and its own tiles at 80%. An empty-line chip takes mint at 20% and a mint label. The tile's own card shows nothing. A drop anywhere else puts the tile back.
- **Scrolling:** the map scrolls while the finger is within 60 points of its top or bottom edge.
- **After the drop:** the tile shows the pending tile colour in its old place until the Mac answers. Nothing is drawn in the new place until the Mac has seen the window there.
- **Moved:** a capsule in the middle of the top bar, at least 44 points tall on the tile colour, growing with the text at the largest sizes so nothing is clipped: “Moved Safari to 4” at 14 point medium, with the app and the workspace semibold, then Undo in mint semibold. Undo's target is the capsule's full height and at least 44 points wide. The capsule leaves after 8 seconds or when Undo is pressed. Under 500 points it sits 8 points below the top bar, centred, which no picture shows.
- **Any other outcome:** its words show in the status control for 5 seconds, in the tones a tap's outcomes use: “Move unconfirmed” and “Target changed” in amber, “Move failed” in red.
- **Move to:** holding a tile without dragging shows a system menu with “Move to” and the workspaces by display, a named one as “2 Research”, the tile's own workspace disabled. A crowded card offers “Move to” on each row of its window list.
- **Reduce Motion:** the lifted tile keeps its size.

## Last lines and asks

![The console with a detail pane: the list, the selected agent's last lines, and its ask with Deny and Allow](design/console/console-detail.png)

Both are off until the owner turns them on in the Mac companion. With either one on, the wide console is two panes, 292 points tall and 12 points apart.

- **List pane:** 400 points wide, with the same rows in one column. The selected row sits on the tile colour.
- **Detail pane:** a 44 point header with the agent's group and name and, opposite, “Jump to it” with an arrow: 36 points tall, a 12 point radius and a hairline edge, in a 44 point target. Below it the **last lines** in 12 point monospaced type with a line height of 1.55, in secondary text, wrapped, the newest at the bottom and older lines cut off at the top. With last lines off, the agent's message sits there instead.
- **Selection:** a tap on a row selects it. Until the owner has picked a row, the selection follows the most urgent agent.
- **An ask:** a card at the foot of the detail pane with a 12 point radius, on amber at 7% with a 1 point ring of amber at 32%. Its label in 11 point bold capitals in amber (“RUN A COMMAND”), then the request in 12.5 point monospaced type, wrapped. Deny on the tile colour and Allow in mint with `#062019` text, each 44 points tall with a 14 point radius and 14 point semibold type.
- **In the sheet:** a tap on a row opens it in place: its last lines, then the ask with Deny, “Jump to it” and Allow in one row of equal buttons.
- **Too long:** when the request does not fit in 8 lines in the card or 10 in the sheet, or the Mac could not send all of it, there is no Allow. The card says “Too long to answer here” in secondary text under the first lines and offers Deny and “Jump to it”.
- **Waking:** Allow and Deny appear at 40% and refuse presses for 0.6 seconds, then fade to full in 250 ms.
- **After an answer:** the card fades out in 200 ms. When the ask was already gone, “Already answered” shows in the status control for 5 seconds.

As built, where the build adds to the above:

- **Lines cut whole.** Lines that do not fit lose the oldest at the top a whole line at a time, so no line shows cut in half. Lines that fit start at the top of their space.
- **A too-long ask** shows the request's first 3 lines above “Too long to answer here”, and Deny and “Jump to it” where Deny and Allow would be. The request wraps at any character, as a terminal does.
- **In the sheet,** a row opened with no ask has its lines and a full-width “Jump to it”. Where the row of three buttons is too narrow, “Jump to it” drops its arrow and keeps its words.
- **Selection** follows the first agent with an ask, then the first waiting, failed and done one, then the first row.
- **Allow needs room as well as lines:** at large text sizes a request of 8 lines or fewer still offers no Allow when its whole card would not fit below the header, or in what the sheet shows at once.
- **What the owner reads is what runs:** controls, escape sequences, bidi overrides and invisible marks in a request are written out, such as `\u{202E}`, and a shell command with anything beyond its command, description and timeout shows its whole input.
- **The status control pulses** when Allow or Deny is pressed while the status is not **Ready**, as a tap's target does, and nothing is sent. While one answer is on its way no other is sent.

## Accessibility

- **Targets** are never under 44 by 44 points.
- **VoiceOver** reads a display's name as a heading, then each card's header as a button with its markers (“Workspace 4, On screen”), each tile with its workspace, app, position and state, then the empty line. A crowded card's diagram reads as a button that opens its window list. A view-only header or label reads “View only” and dimmed. A map in doubt reads “Out of date” on every element.
- **Text size:** type follows the owner's setting. A card's diagram keeps its size and its header grows with the label. At accessibility sizes tile names hide, “On screen” becomes the dot, and Previous Workspace shows its arrow alone.
- **Colour is never the only signal:** on screen is also a thicker outline and words or a dot, and every status has words.
- **Agents:** the console reads as a group named “Agents” with its summary. A row reads its group and name, state, message and age (“api, auth. Waiting. Wants to run a command. 1 minute ago”). A marked tile adds its count (“1 agent waiting”). An ask reads its label and the whole request before its buttons.
- **Names, titles and moves:** a named card's header reads “Workspace 2, Research” and offers Rename as an action. A tile with a title reads its app, then the title. Every tile that can move offers “Move to” as an action, so no move needs a drag.
- **Agent states have words too:** in the row, in the summary, and under a marked tile's name. A small tile has no room for them: its state is in its accessibility label, and on screen its corner mark's shape and the tile's ring carry it, a ringed dot for waiting, a ringed diamond for failed and a dot with no ring of its own for done.

## The built panel

Drawn by the hosted tests from a fixture desk like the one in the reference pictures, with stand-in icons. `build/panel-screenshots` gets a fresh set on every test run.

![The built panel full screen at 1194 points](design/built/panel-1194.png)

<img src="design/built/panel-375.png" alt="The built panel at 375 points" width="280"> <img src="design/built/panel-320.png" alt="The built panel at 320 points" width="240">

<img src="design/built/panel-state-slow-tap.png" alt="A slow tap: the pending tile lit, the rest dimmed" width="200"> <img src="design/built/panel-state-switch-failed.png" alt="Switch failed" width="200"> <img src="design/built/panel-state-paused.png" alt="Spaceman paused" width="200"> <img src="design/built/panel-state-locked.png" alt="Mac locked" width="200">

<img src="design/built/card-pending-header-1194.png" alt="A card at 1194 points whose header's tap is pending: the mint shape inset inside the header, the label on its middle" width="303">

The agent console, names and titles, drawn from the same fixture desk with five invented agents:

![The built console at 1194 points: two columns under the map, the terminal tile marked 1 waiting](design/built/console-1194.png)

<img src="design/built/console-375.png" alt="The console as one bar at 375 points" width="240"> <img src="design/built/console-375-sheet.png" alt="The sheet the bar opens" width="240"> <img src="design/built/names-375.png" alt="Named workspaces at 375 points" width="240">

![The console dimmed, its summary reading Not updating](design/built/console-1194-stale.png)

![Named workspaces at 1194 points](design/built/names-1194.png)

![Window titles at 1194 points](design/built/titles-1194.png)

The detail pane, last lines and an ask, drawn from the same fixture desk with invented lines and an invented request:

![The built console with a detail pane at 1194 points: the list, api · auth's last lines and its ask with Deny and Allow](design/built/console-detail-1194.png)

![A request too long to answer here: its first lines, Deny and Jump to it, and no Allow](design/built/console-ask-too-long-1194.png)

![Last lines on and answers off: the detail pane with no ask](design/built/console-lines-1194.png)

<img src="design/built/console-detail-375-sheet.png" alt="At 375 points: a row opened in the sheet with its lines and its ask, Deny, Jump to it and Allow in one row" width="240"> <img src="design/built/console-ask-too-long-375-sheet.png" alt="At 375 points: a request too long to answer in the sheet, with Deny and Jump to it" width="240"> <img src="design/built/console-lines-375-sheet.png" alt="At 375 points: a row opened in the sheet with its lines and Jump to it, answers off" width="240">

Moving a tile, drawn from the same fixture desk: Safari from Workspace 5 held over Workspace 4, and the panel after the drop.

![A tile held over another card at 1194 points](design/built/move-drag-1194.png)

![After the drop at 1194 points: Moved Safari to 4 with Undo in the top bar](design/built/move-done-1194.png)

<img src="design/built/move-drag-375.png" alt="A tile held at 375 points" width="240"> <img src="design/built/move-done-375.png" alt="After the drop at 375 points, the capsule under the top bar" width="240">

Where the built panel differs from the reference pictures:

- **Empty line:** capsule buttons where the pictures show bare numbers, as the page says.
- **Top margin:** the top bar sits below the iPad's status bar, so it starts lower than in the pictures.
- **Icons:** the fixtures use stand-in icons and app names; the real panel shows each app's own icon.
- **The terminal in the fixtures** has three windows on the map, so with titles on each of them shows its title; in the reference picture the one Rex window keeps its name. Its mark sits under the title either way.
- **The sheet** has no header of its own, as in the picture; VoiceOver hears it as the group “Agents” with its summary.
- **The empty line** keeps its capsules, as above, where the console pictures show bare numbers.
- **The detail pane** matches `console-detail.png` in layout, type and colour. The fixture's eight lines take more room than the picture leaves above a one-line ask, so the oldest line is cut, whole, at the top; in the picture all of them fit. The fixture desk's terminals carry the mark where the picture's Rex window does.
- **The sheet with an ask** is described in words only in the reference; the built one shows the row, its lines, then the ask with three equal buttons.
- **The lifted tile** is drawn by the system while a finger holds it, with the system's own lift and shadow; the panel hands it the tile at 106% on the pressed colour with its edge. The built pictures place that same view where the finger is, since no finger holds it in a test.
- **While a tile is held** every label on the empty line becomes a chip, view only ones included, because a window can be dropped on any workspace. The chip under the finger also wears a 2 point mint ring, as the card under the finger does, so colour is not its only signal.
- **Under 500 points** the capsule sits 8 points below the top bar and covers the first display's heading while it shows.
- **The move pictures** show the one-pane console; the detail pane in the reference comes with last lines and asks.
- **Two displays with one name** both head their group of the “Move to” menu with that name, in the Mac's order, as their headings on the map do.

