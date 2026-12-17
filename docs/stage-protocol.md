# Stages in Kallos

A stage is an output that has been taken out of the desktop to show one
thing: an assistant's avatar, a dashboard, a film or a painting. The
pointer doesn't travel onto it, windows aren't placed on it, and it shows
one surface at a time. That surface is an **act**.

> [!NOTE]
> `kallos_stage_v1` is a draft. No compositor serves it yet, and it may
> change without a new version.

## Terms

| Term | Means |
|---|---|
| Stage | An output reserved for one surface, outside the desktop |
| Act | A surface shown on a stage |
| Ambient act | An act that shows only while no foreground act is on the stage |
| Foreground act | An act that covers every ambient act on its stage |
| Engaged | An act holding the seat's keyboard or gamepads, granted by the person |
| Prompt | kosmos's question to the person before an act is engaged |

## Why a New Protocol

The existing protocols each lack part of what a stage needs.

| Existing protocol | What it lacks |
|---|---|
| layer-shell background | Doesn't keep windows or the pointer out, and any number of clients may stack |
| xdg fullscreen | Windows follow focus rules, and the person can move them off the output |
| DRM lease | Hands over the raw output, with no compositing, input routing or fallback |

A stage is an ordinary `wl_surface`, so the protocols that describe content
(content type, tearing control, presentation time, colour management) still
apply. The stage protocol adds only the role, the layers and engagement.

## Making a Stage

The person chooses which outputs are stages in hajime's display settings.
hajime saves the choice through kallosd, and kosmos applies it. A client
can list stages but can't make or unmake one.

When every output left is a stage, kosmos turns the stages back into
desktop outputs. Every act is withdrawn, and an act kosmos was holding for
a window (see below) becomes a window again. Kallos has no kiosk mode, so
a session always has somewhere to put windows.

## Showing Something

An app claims a stage with an act in one of two layers.

| Layer | Use | Shows when |
|---|---|---|
| Ambient | Art, a dashboard, an idle assistant | No foreground act is on the stage |
| Foreground | A film, an assistant that is speaking | Always, newest on top |

Within a layer the newest act is on top. The others wait while kosmos keeps
their last buffer, so the act below shows again at once when the top one
leaves. An assistant moves between layers as it starts and stops speaking.

Any client may see the stages, so a film player can offer "Play on: Desk
panel". kosmos grants or denies each claim, and kallosd keeps the list of
apps allowed to claim.

### Send to Stage

Apps that don't speak the protocol still reach a stage. When an app hasn't
claimed a stage, or its claim was denied, its window chrome shows a
**send to stage** button. kosmos then shows the window on the stage as a
foreground act: fullscreen, without chrome, and taken out of the desktop
layout. Sending it back returns the window to where it was.

## Input

### Touch

When a touchscreen is mapped to a stage, touches there go to the act on
top, as `wl_touch` always goes to the surface touched. They never move
keyboard focus or raise a window. The pointer never enters a stage.

### Engaging the Keyboard and Gamepads

An act can ask for the seat's keyboard or gamepads, taking them from the
window that has them. Because that interrupts the person (in the middle of a
game, for instance), kosmos always asks first. The act never sees the
prompt and can't answer it.

kosmos shows the prompt as an overlay notification on the output the person
is at. On a stage with a touchscreen, the prompt is also shown on the stage.
A stage without touch, such as a laptop panel beside a TV, can't be
answered on the stage itself, so the overlay is required.

| Answer with | Accept | Decline |
|---|---|---|
| Gamepad | Home held, then south | Home held, then east |
| Pointer or touch | The overlay's accept button | The overlay's decline button |
| Stage touchscreen | The prompt on the stage | The prompt on the stage |

The Home chords keep the game's input intact while the prompt is up. Home
is kosmos's already, so the game never sees the answer. A prompt that times
out counts as declined.

While an act is engaged:

* kosmos shows a badge on the output the person is at, naming the act.
* The game gets `leave` on the pads, and the virtual pad's gate closes.
* Home held, then east, gives the input back. A client can't stop that.

The input goes back to the window that had it, or to the focused window
when that one is gone. An act that stops being shown is disengaged first.

Only one act per seat can be engaged or asking at a time. All of the seat's
pads go to the act, as pad focus always takes all of them.

## Stage Behaviour

| When | The stage |
|---|---|
| No act has claimed it | Blank, with the panel powered down |
| The act on top calls `rest` | May power down until the act commits again |
| The session is locked | Per stage: keeps showing (art) or blanks (private dashboards) |
| It is unplugged | Its acts are withdrawn and may claim again when it returns |
| It is a transparent panel | Black is see-through, so acts draw on black, not with alpha |

## Not Yet Covered

| Gap | Possible answer |
|---|---|
| Light-field displays need calibration and many-view rendering | A calibration blob in a later version, or a DRM lease |
| Two players where only one wants the assistant | Engage only the pad that accepted the prompt |
| Which acts may keep showing while locked | A per-stage setting in hajime |
