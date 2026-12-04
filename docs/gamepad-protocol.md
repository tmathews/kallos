# Gamepad navigation as a Wayland protocol

Design notes from the 2026-12-04 session, for whoever picks this up next.
Tracker: `#84rc` in the root `.bugs/` (its notes are the same decisions,
shorter). Nothing here is built yet.

## Why

Today kallosd reads the pads and broadcasts navigation actions over the
daemon socket (`topic::PAD`) to every subscriber. Each subscriber guesses
whether its own UI is showing — hajime while shown, kosmos while the overview
is open — and kosmos tells kallosd when it holds the pad (`domain::PAD`
ON/OFF) so a Home tap closes the overview instead of opening the overlay.
That is focus routing rebuilt by hand, and an ordinary app (library's TV UI,
yggdrasil) gets no pad navigation unless it opens a daemon connection and
guesses too.

The compositor already knows focus, lock state and idle activity. Pad
navigation should be routed by it, over Wayland, like the keyboard.

## The template: kallos-appearance-v1

The same session built our first protocol of our own, and this one should
follow its shape:

- The XML lives in `kallos-lib/protocols/`. kallos-lib generates the client
  code from it (`src/window/wayland/appearance.rs`), kosmos the server code
  from the same file (`kosmos/src/appearance_v1.rs`), both with
  `wayland-scanner`. `apps/globals-client` builds C bindings from it too.
- A manager global, a per-surface object, `already_exists` for a second
  object on one surface, property events ended by `done`.
- kallos-lib exposes plain values and "changed" flags on `Platform`; apps
  never touch the protocol.
- Tests: `kosmos/scripts/apps-check.sh globals-client` (the wire), and
  `scripts/rig.sh verify` (end to end, by grepping a log line the app prints).

Rule of thumb agreed for what belongs on Wayland: how a surface is presented,
and which surface input goes to. Commands and system state stay on the daemon
socket.

## Decisions

1. **Never proxy raw pad input, never grab the device.** Games read the pad
   themselves (SDL, Steam Input) and must keep doing so with nothing of ours
   in between. A 1000 Hz controller stays as fast as it is. This is the
   answer to the latency worry: gamers are not on our path.
2. **kosmos owns the pads**, not kallosd. Reasons: no dependence on kallosd's
   event loop (D-Bus, audio, Wi-Fi) for input; kosmos is already the input
   authority; the PAD ON/OFF handshake, the pad idle-activity relay and the
   broadcast disappear; the greeter has no kallosd, so pad input at login
   only works this way.
3. **Permissive, two layers.** Nothing is enforced; an app may ignore both.
   - **A. Advisory pad focus.** kosmos tells a surface "the pad is yours" or
     "stand down". No input on the wire.
   - **B. Navigation actions** for kallos-lib apps, delivered to the
     pad-focused surface, so our UIs need no device code.
4. **Pad focus is its own notion, not keyboard focus.** It follows keyboard
   focus onto a surface that declared interest, and otherwise stays with the
   last interested surface — so typing in one window while driving another
   with the pad works. kosmos takes it for itself while its overview or
   pocket strip is open.
5. **Background listeners keep working** (input recorders, a fighting-game
   input display): they read the device and ignore the notice.

## Protocol sketch (not final)

```
kallos_pad_manager_v1                    (global, not privileged)
  destroy
  get_pad(new_id, wl_surface)            error: already_exists
                                         creating one declares interest

kallos_pad_v1                            (per surface)
  destroy
  event enter                            the pad is this surface's
  event leave                            stand down
  event press(time_usec, action)         a navigation action went down
  event release(time_usec, action)       and came up
  event repeat_info(delay_ms, rate_ms)   the client repeats, as wl_keyboard
```

- Actions are the existing `pad_action` set in `kallos-lib/src/ipc/proto.rs`
  (up/down/left/right, accept, back, prev, next, x, y, …). Positional, not
  labelled. No raw sticks or triggers in v1.
- Layer A is `enter`/`leave` alone; an app that reads the device itself
  binds the object and ignores `press`/`release`.
- Actions kosmos consumes never reach clients: Home, double-Home, the
  Home-held window chords, and everything while its own UI holds the pad.

## Latency rules

- Send from the loop as the device is read, never aligned to a frame.
- Carry the device's timestamp, so latency can be measured end to end.
- Press and release with client-side repeat; no repeated pulses on the wire.
- Wait-then-decide (the 250 ms Home window) stays on Home only.
- These are design rules, not measurements. Measure before claiming a number.

## What moves

- `kallosd/src/sys/pad.rs` → kosmos. The device reader (raw evdev over libc,
  an inotify watch on `/dev/input`, pads qualified by capability because
  keyboards expose joystick nodes) and `Logic`, the fd-free and unit-tested
  timing part: Home tap window, chords, held-direction repeat, stick
  hysteresis, the Steam Input duplicate filter. `Logic` belongs in
  kosmos-core; with client-side repeat its repeat half goes away.
- libinput still ignores joysticks, so kosmos reads the nodes itself, by the
  same uaccess ACL kallosd relies on. A nested kosmos acts only while its
  host window has focus.
- A Home tap becomes kosmos asking kallosd to toggle the overlay, as hot
  corners do.
- `kallosctl pad <word>` stays as an injection path for tests (relayed to
  kosmos), since a fake uinput pad would be seen by Steam on this machine.
- kallos-lib: `Platform` gains pad focus and pad events beside the keyboard;
  `Interact`'s directional focus already consumes actions.
- Consumers to port: hajime (`status.rs`, its PAD subscription), kosmos's own
  overview/pocket (`kosmos-core` `grid::pad`), then library.

## Known limits of a permissive design

- **Foreign games follow their own rule.** A game that never implements the
  protocol keeps reading the pad while kosmos's overview is open, so one
  press can act in both. Most games use SDL, which ignores the pad without
  keyboard focus; kosmos dropping keyboard focus while it holds the pad would
  quiet them. Whether the overview already does that is not checked.
- **The Home button is shared.** Steam reads the same button as its Guide
  button. Only an exclusive grab would stop that, and a grab takes the pad
  away from games entirely.
- **Strict enforcement is out of scope.** Handing the device to the focused
  app and revoking it on focus loss breaks every existing game.

## Later, opt-in: a gated virtual pad

For apps without the protocol: hide the real pad and expose one virtual pad
(uinput) that kosmos stops feeding — neutral state — while it or one of our
UIs holds the pad. Gate the flow; do not connect and disconnect on focus
(games handle hotplug badly, Steam re-wraps every new device). It fixes both
leaks above. Costs: we become a proxy (dedicated thread, latency to be
measured); rumble, gyro, touchpads, LEDs and controller identity must be
carried across or are lost; hiding the real nodes (evdev and hidraw) needs a
privileged permission piece and hides them from Steam too; a virtual pad is
visible to every app in the session, so it is gating, not per-app access.
Prior art, from memory and unverified: Steam Input, InputPlumber,
MoltenGamepad.

## To verify before building

- Does kallosd act on pads while the session is on another VT? (Its own open
  fds are not revoked.)
- Does the greeter's kosmos get the uaccess ACL on joystick nodes?
- What the overview does with keyboard focus today.
- Why dromos (`src/gamepad.rs`) and techne (`src/app.rs`) touch `/dev/input`
  themselves, and whether either should move.
- How the lock screen should get the pad (phylax has no pad input today).
- Upstream: whether any Wayland gamepad protocol has landed since.
- Steam's hiding mechanism and InputPlumber's, if the virtual pad is pursued.

## Suggested order

1. Move the reader and `Logic` into kosmos, keeping today's behaviour: kosmos
   feeds its own overview directly and, for now, still tells hajime through
   kallosd. Check Home, double-Home and the chords on a real pad.
2. Write the XML; serve it from kosmos; pad focus rules; `globals-client`
   checks (advertised, enter on focus, leave, `already_exists`).
3. kallos-lib `Platform` API; port hajime off `topic::PAD`.
4. Remove `topic::PAD`, `domain::PAD` ON/OFF and the pad idle relay from
   kallosd and the IPC codec.
5. Port library; add a `rig.sh verify` check driven by `kallosctl pad`.
6. Measure latency with the timestamps.
