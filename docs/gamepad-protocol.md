# Gamepad navigation as a Wayland protocol

Design notes from the 2026-12-04 session, for whoever picks this up next.
Tracker: `#84rc` in the root `.bugs/` (its notes are the same decisions,
shorter).

## Status (2026-12-04)

Steps 1 to 4 of the order at the bottom are built: kosmos reads the pads and
serves `kallos_pad_v1`, kallos-lib has `Platform::enable_pad`, hajime is
ported, and kallosd reads no pad. Checked with `apps/pad-client` (focus, on
the wire) and `scripts/rig.sh verify` (injected actions, end to end). **Not
checked on a real pad**: Home, double Home, the chords, hotplug and repeat
feel all ran through injection and unit tests only. Left: library (step 5),
the latency measurement (step 6), the lock screen, and the virtual pad.

Where it is: `kallos-lib/protocols/kallos-pad-v1.xml`; `kallos-lib/src/pad.rs`
(the actions and the repeat, shared) and `src/window/wayland/pad.rs` (the
client); `kosmos/core/src/pad.rs` (`Logic`), `kosmos/src/pad.rs` (the reader
and the routing), `kosmos/src/pad_v1.rs` (the server and pad focus).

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

## The protocol, as built (version 1)

```
kallos_pad_manager_v1                    (global, not privileged)
  destroy
  get_pad(new_id, wl_surface)            error: already_exists
                                         creating one declares interest

kallos_pad_v1                            (per surface)
  destroy
  event repeat_info(delay, interval)     ms; the client repeats, as wl_keyboard
  event enter                            the pad is this surface's
  event leave                            stand down; what was held is released
  event press(time_hi, time_lo, action)  a navigation action went down
  event release(time_hi, time_lo, action) and came up
```

- Ten actions, with wire values of their own: up, down, left, right, accept,
  back, prev, next, x, y. Accept and back are positional; x and y follow the
  label the driver reports. The right stick's zoom stays kosmos's. No raw
  sticks or triggers in v1.
- The time is the evdev event's, in microseconds on `CLOCK_MONOTONIC` (the
  reader sets `EVIOCSCLOCKID` on its own open file), in two 32-bit halves.
- A release is sent only for a press the surface saw; nothing is replayed on
  enter.
- In kallos-lib it is opt-in (`Platform::enable_pad`), like the tablet: a
  window that had a pad object and ignored it would take the pad from the one
  the user meant to drive. `take_pad_events` carries the repeats, and
  `next_repeat_deadline` covers them.
- Pad focus stays with the last interested surface only while it is on
  screen (a window in a shown cell, a mapped layer surface). Behind the lock
  only a lock surface can hold it, and a Home tap does nothing.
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
  For that relay `msg::PAD` and `topic::PAD` stay in the codec, with kosmos
  the one subscriber; the ON/OFF handshake and hajime's subscription are
  gone. A headless kosmos opens no device, so a test never acts on the
  user's pad.
- kallos-lib: `Platform` gains pad focus and pad events beside the keyboard;
  `Interact`'s directional focus already consumes actions.
- Consumers to port: hajime (`status.rs`, its PAD subscription), kosmos's own
  overview/pocket (`kosmos-core` `grid::pad`), then library.

## Known limits of a permissive design

- **Foreign games follow their own rule.** A game that never implements the
  protocol keeps reading the pad while kosmos's overview is open, so one
  press can act in both. Most games use SDL, which ignores the pad without
  keyboard focus, so kosmos takes the keyboard off the window (not off an
  overlay or the lock screen) for as long as its overview or pocket strip is
  open, however it was opened, and gives it back on close. A game that
  enables SDL's background events, or reads the device without SDL, is not
  quieted; a Proton game is only if it stops on losing focus itself.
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

Answered while building:

- Another VT: moot for kallosd now. kosmos drops pad input, and pad focus,
  while its session is paused.
- dromos reads the pad as a game controller (analog axes), so it keeps its
  own reader; it could use `enter`/`leave` in place of its keyboard-focus
  rule. techne opens nothing under `/dev/input`.

Still open:

- Does the greeter's kosmos get the uaccess ACL on joystick nodes?
- Whether taking the keyboard away during the overview quiets real games
  (built, checked only with a test client), and whether a window that
  pauses or mutes on losing the keyboard makes it a nuisance.
- How the lock screen should get the pad: the compositor side is ready (a
  lock surface with a pad object holds it); phylax does not ask yet.
- Upstream: whether any Wayland gamepad protocol has landed since.
- Steam's hiding mechanism and InputPlumber's, if the virtual pad is pursued.

## Suggested order

1. Done, except the real-pad check: the reader and `Logic` are in kosmos.
   (The interim relay to hajime through kallosd was skipped; steps 1 to 3
   landed together.)
2. Done: the XML, the server, the focus rules; the checks are a client of
   their own, `apps/pad-client`.
3. Done: `Platform::enable_pad`; hajime is off `topic::PAD`.
4. Done: `domain::PAD` ON/OFF and kallosd's reader and idle relay for pads
   are gone. `topic::PAD` stays as the injection relay (see "What moves").
5. Port library; add a `rig.sh verify` check driven by `kallosctl pad`.
6. Measure latency with the timestamps.
