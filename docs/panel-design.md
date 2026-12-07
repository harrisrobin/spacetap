# The panel's look and feel

How the iPad panel looks, lays itself out and moves. What a **tap** does and what each status means is in [the plan](native-ipad-workspace-panel-plan.md). This page is the visual target: every change to the panel is checked against these pictures.

![The panel full screen: workspace cards for two displays side by side, one card per display outlined in mint](design/panel-wide.png)

![The panel beside another app at 375 points and in Slide Over at 320 points: the same cards, two per row, icons without names](design/panel-narrow.png)

![Four states: a slow tap with the rest dimmed, Switch failed, Spaceman paused, and Mac locked](design/panel-states.png)

The pictures come from a web prototype, so they fix layout, colour and motion. The native panel uses the system font and system controls and tunes the last of the feel on a real iPad. [Pictures of the built panel](#the-built-panel), drawn from test fixtures, are at the end of this page.

## What it is for

The panel sits beside a Mac all day. Its owner glances at it while typing and reaches over to tap. Four rules follow, and they settle any question this page leaves open.

1. **One signal says what is on screen.** A mint outline, once per display. Nothing else uses mint as an outline.
2. **The panel is the desk in miniature.** A card has the shape of its display, and a tile sits where its window sits.
3. **Nothing moves unless the desk changed.** Card sizes are fixed for a panel width. Cards never reorder, resize or scroll on their own.
4. **Quiet while everything is fine.** Colour and movement appear only when something needs the owner.

## Structure

- **Top bar.** The status control at the leading edge and **Previous Workspace** at the trailing edge. No title. The bar stays put while the map scrolls.
- **A group per display,** in the Mac's order. Its heading is a small outline in the display's shape, then the display's name.
- **Workspace cards,** in the Mac's order. A workspace gets a card when it has tiles, is on screen, or its tile details are unavailable. A card is a 44 point header over a diagram. The header shows the workspace's label and its markers and is the target that selects the workspace. The diagram is the display in miniature, and each tile in it is the target that selects that window.
- **The empty line,** below a display's cards: the word “Empty”, then the labels of its workspaces with no tiled windows that are not on screen. A label that accepts taps is a button. A **view only** label is plain text.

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
| pending header | mint at 16% | a card header or empty-line button whose tap awaits its answer |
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

- **Workspace label:** 22 point bold, rounded design, tabular digits. The header is 44 points, or the label's line height plus 16 when that is taller.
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

## Accessibility

- **Targets** are never under 44 by 44 points.
- **VoiceOver** reads a display's name as a heading, then each card's header as a button with its markers (“Workspace 4, On screen”), each tile with its workspace, app, position and state, then the empty line. A crowded card's diagram reads as a button that opens its window list. A view-only header or label reads “View only” and dimmed. A map in doubt reads “Out of date” on every element.
- **Text size:** type follows the owner's setting. A card's diagram keeps its size and its header grows with the label. At accessibility sizes tile names hide, “On screen” becomes the dot, and Previous Workspace shows its arrow alone.
- **Colour is never the only signal:** on screen is also a thicker outline and words or a dot, and every status has words.

## The built panel

Drawn by the hosted tests from a fixture desk like the one in the reference pictures, with stand-in icons. `build/panel-screenshots` gets a fresh set on every test run.

![The built panel full screen at 1194 points](design/built/panel-1194.png)

<img src="design/built/panel-375.png" alt="The built panel at 375 points" width="280"> <img src="design/built/panel-320.png" alt="The built panel at 320 points" width="240">

<img src="design/built/panel-state-slow-tap.png" alt="A slow tap: the pending tile lit, the rest dimmed" width="200"> <img src="design/built/panel-state-switch-failed.png" alt="Switch failed" width="200"> <img src="design/built/panel-state-paused.png" alt="Spaceman paused" width="200"> <img src="design/built/panel-state-locked.png" alt="Mac locked" width="200">

Where the built panel differs from the reference pictures:

- **Empty line:** capsule buttons where the pictures show bare numbers, as the page says.
- **Top margin:** the top bar sits below the iPad's status bar, so it starts lower than in the pictures.
- **Icons:** the fixtures use stand-in icons and app names; the real panel shows each app's own icon.

