# Gamepad navigation as a Wayland protocol

Design notes from the 2026-12-04 session, for whoever picks this up next.
Tracker: `#84rc` in the root `.bugs/` (its notes are the same decisions,
shorter).

## Status (2026-12-05)

**The protocol is `kallos_gamepad_v1` now**, a gamepad whole (buttons,
axes, identity, focus, the player number; sensors, touchpads, rumble and
lights drafted in it and not yet carried). It replaced `kallos_pad_v1`, the
navigation-action protocol the sections below were written for, on
2026-12-05: "A full gamepad protocol", further down, is the one that is
built. What those older sections say of focus, Home, the latency rules and
kosmos's own navigation still holds; what they say of actions on the wire
does not.

Checked with `apps/pad-client` (the gamepad described, focus, on the wire)
and `scripts/rig.sh verify` (injected buttons, end to end, the overlay
taking the pad). On a real pad the same day (8BitDo Ultimate 2 over
Bluetooth, announced with 14 buttons and 6 axes): hajime navigates by d-pad
and stick through `Nav` as it did before.

Where it is: `kallos-lib/protocols/kallos-gamepad-v1.xml`;
`kallos-lib/src/gamepad.rs` (the buttons' and axes' names, and `Nav`, the
navigation a client makes of them), `src/pad.rs` (the actions and the
repeat) and `src/window/wayland/pad.rs` (the client);
`kosmos/core/src/pad_model.rs` (a device as the protocol describes it),
`kosmos/core/src/pad.rs` (`Logic`, kosmos's own navigation),
`kosmos/src/pad.rs` (the reader and the routing), `kosmos/src/gamepad_v1.rs`
(the server and pad focus).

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

## The first protocol, kallos_pad_v1 (replaced 2026-12-05)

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

## A gated virtual pad

Built 2026-12-04. First as an unprivileged off/on setting: kosmos grabbed
each real pad and made a uinput twin. Tried on a real pad (8BitDo Ultimate
2) the same day, that failed with the first game: the grabbed pad was still
listed, silent, ahead of its twin, and the game (SDL3, taking the first pad
it finds, as many do) opened it. So the real pad is hidden by a udev rule
instead. That ran on the same pad the same day, with the rule installed:
the twin, the gate in a game (SDL3) and turning it off and on work. A VT
switch was confirmed on 2026-12-05 (the pad goes with the seat and comes
back with its twin). As built:

- `kosmos/data/udev/72-kallos-gamepad.rules` (installed to `/etc/udev/
  rules.d` by `scripts/install.sh`) takes the evdev and joydev nodes of
  every real joystick away from the seat's user: no uaccess ACL, mode 0600.
  An app cannot open a real pad and does not list it. uinput devices (the
  twins, Steam Input's pads) are left alone. The rule also opens
  `/dev/uinput` to the seat's user, as Steam's own rule does.
- It hides a gamepad's hidraw node as well (added 2026-12-05). With the pad
  on Bluetooth (2dc8:6012) the same game opened `/dev/hidraw18` and never
  the twin: SDL has a hidraw driver for that id, and prefers it. A gamepad's
  hidraw node is told from the rest by its HID descriptor (an application
  collection that is a joystick or a game pad; `kallos-act hid-is-gamepad`),
  so a pad's vendor interface — where `bitdo` configures and flashes the
  8BitDo — and a keyboard's raw HID interface (`fwpad`, QMK) stay open. Of
  every hidraw node on the machine that day only the Bluetooth pad's
  matched. Lost to apps while a pad is hidden: what only that node carries
  (gyro, a DualSense's touchpad and lights, rumble where the kernel driver
  has none).
- kosmos's pad reader finds a pad it may not open by what sysfs says of it,
  and the event loop opens it through the seat session (libseat: seatd or
  logind), as libinput gets a keyboard. Such a pad is grabbed and gets a
  twin with the same identity, name, buttons and axes, so a game's mapping
  for the pad fits the twin. The reader thread copies each event across as
  it reads it.
- A pad kosmos can open directly is read as before, ungrabbed, with no
  twin.
- The twin is at rest (buttons up, sticks centred, triggers released) while
  the gate is closed: the overview or the pocket strip is open, a surface
  holds pad focus, the session is locked, or Home is down. Home never
  reaches a twin. When the gate opens the sticks are where they are, but a
  button already down stays up until pressed anew.
- While a twin is up, the keyboard going to a window without a pad object
  takes pad focus away from the last surface that asked: such a window can
  be driven now, through its twin.
- A VT switch revokes the pads with the seat: the twins go, and are made
  again on the way back. A nested kosmos cannot open a hidden pad; it reads
  the twin, as any app does. The greeter's kosmos has its own seat session
  and reads the pad the same way.
- `gamepad.virtual` (the `input` file, default on, live through
  `kallosctl input gamepad.virtual off`) is the switch. Off gives apps the
  real pads back, every node of them, and there are no twins: for Steam,
  and for a tool that talks to the pad itself (`bitdo test`, `bitdo rumble`
  over Bluetooth). The rule hides nothing while `/run/kallos/pads-released`
  exists; a kosmos on hardware has the suite's helper make or remove that
  file and send udev a `change` for each pad node, at start and whenever
  the setting turns, and the reader lets go of a pad whose node changed
  hands and takes it again the other way. `/run` is empty at boot, so pads
  start hidden.
- Rumble crosses the twin where the real pad has the kernel's (evdev
  force feedback): a game's effects on the twin run the real motors, and a
  closing gate stops them. Not carried by the twin: gyro, touchpads, LEDs,
  and rumble that only a pad's hidraw node offers.
- Hidden along with the pads: the joystick-tagged nodes keyboards and
  macropads expose (libinput gets its devices from the seat, so nothing of
  ours minds). On another desktop on the same machine no app sees a pad
  while the rule is installed.

### kallos-act, the privileged helper

`kallosd/src/bin/kallos-act.rs`, installed beside the other binaries; std
only. For what a component needs done as root and cannot get from logind,
udisks or a udev rule alone. Built for the pads, meant for whatever comes
next:

- An action is a fixed word (`pads release`, `pads hide`); nothing takes a
  command. It logs who asked to the journal (`-t kallos-act`).
- It runs through pkexec. `kallosd/data/polkit/org.kallos.act.policy` has
  one polkit action per helper action, told apart by the first argument, so
  each answers "who, and with a password?" for itself. `pads` is allowed to
  the user at the active local session with no prompt: releasing only gives
  back what every desktop gives by default. An action that does prompt will
  need a polkit agent in the session; there is none of ours yet.
- The caller's side is `kallos::act::run` (kallos-lib), which blocks: call
  it off the event loop.
- The policy is installed only when the bin directory is root's, as
  sentinel's is.

Confirmed 2026-12-05 after a reboot with the rule installed: of nineteen
hidraw nodes only the Bluetooth pad's went to mode 0600 with no ACL; the
macropad's, the Moonlander's and the 8BitDo dongle's vendor interface kept
theirs; kosmos opened the pad through the seat and made its twin. (udevadm's
dry run cannot show this: it does not execute the rule's `PROGRAM`.)
The switch was confirmed the same day: off released the pad (`bitdo test`
read it), on hid it again, and with the pad on Bluetooth the game opened
the twin and the gate held. Steam (2026-12-05, with #6wec and #kvqc fixed): it runs beside the rule
and takes the twin for an Xbox controller. Unverified: a game under Steam Input
end to end; the login screen (#xy1z).

A program already running does not follow the switch, and is restarted
after it. Released, the pad's nodes change owner under a udev `change`
event, and SDL acts on `add` and `remove` only: it sees the twin go and
never learns the pad can be opened. Hidden again, a program that has the
pad's hidraw node open keeps it, past the gate, until it closes it. The
helper sends `change` on purpose: that is what happened, and a synthetic
`add` invites an app to list the pad twice.

Direction, decided 2026-12-05: a full gamepad protocol (controls, sensors,
rumble and lights in one interface, as tablet-v2 is for tablets) is the
interface proper, and the suite's own apps will use it; the twin stays as
the route for apps that do not speak it, which is most of them for the
foreseeable future. Both are to be fed from one pad model inside kosmos.
Not designed yet.

Code: `kosmos/core/src/pad_twin.rs` (the gate, tested), `kosmos/src/
pad_virtual.rs` (the device; a hand-run test makes a twin of a uinput
stand-in), `kosmos/src/pad.rs` (the reader, the session open). Next:
rumble through the twin; a HID-level twin (uhid) for what only hidraw
carries; a pad protocol for Wayland clients that carries all of it.

The design notes it was built from:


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

The proxy hop, measured 2026-12-04 with `kosmos/core/examples/pad-latency.rs`
(evdev read on a dedicated thread, uinput write, a second reader; synthetic
reports, no real pad yet): it adds one thread wake-up. Idle desktop at
250 Hz: 73 µs median, 131 µs at p99, 290 µs worst. At 1000 Hz, where the
core never sleeps: 11 µs median. With all 16 cores busy: 7 µs median, 37 µs
at p99, but 0.7 ms at p99.9 and 3 ms worst, at normal priority. So the cost
is far below a 4 ms pad poll in the common case, and the tail under load is
the thing to fix: the proxy thread wants realtime priority, which the user
session refuses today (RLIMIT_RTPRIO is 0).

The same on the user's 8BitDo Ultimate 2 (`--pad`, 6276 reports in 15 s,
desktop otherwise idle): 73 µs median, 114 µs at p99, 236 µs worst, none
lost. The synthetic source was a fair stand-in.

Decided 2026-12-04: the loaded tail is not a blocker. Every core at 100% is
a system in trouble anyway, so the proxy starts at normal priority; if the
tail ever shows up in use, thread priority or core affinity is the remedy
to try then.

### How others hide the real pad (researched 2026-12-04)

**Steam Input does not hide it.** It asks. Steam sets
`SDL_GAMECONTROLLER_IGNORE_DEVICES` (a VID/PID list) in the game's
environment and SDL drops those devices, from its joystick API and its
HIDAPI drivers alike; Proton's winebus honours the same variable. Steam's
own virtual pad (28de:11ff) is let through by
`SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD`. No grab, no permission
change, nothing privileged was found (Steam is closed, so that is from SDL,
Proton and Valve's docs). A game that reads evdev or hidraw without SDL sees
both pads; the double-input reports are exactly those. Steam itself reads
the pad over hidraw, which its udev rules (`60-steam-input.rules`) open to
the user, along with `/dev/uinput`.

**InputPlumber and Handheld Daemon really hide it, as root.** Read from
InputPlumber's source (0.85.0, `src/udev/mod.rs`, after HHD's `hide.py`):
an exclusive grab (`EVIOCGRAB`) on the evdev node, and udev rules written
at runtime to `/run/udev/rules.d` that set the evdev, js and hidraw nodes
to mode 000, group root, without the uaccess tag and ACL; the node is then
unlinked and re-made with `mknod`. hidraw has no grab, so mode 000 is all
that keeps Steam and SDL's HIDAPI out, and a descriptor opened before the
hiding keeps working: Steam winning that race at boot leaves a dead
player 1 (their issue #812). A crash leaves the pad hidden until the next
start. Rules keyed on `hidrawN` went stale across suspend (#732, #769). The
virtual side is uinput for an Xbox pad (rumble forwarded) and uhid for
pads with gyro and touch, under the emulated pad's identity, not the real
one's.

What it means here: hiding from an SDL game needs no privilege (the
environment variable, or a grab for evdev readers), but a game run by Steam
reads Steam's pad, which Steam feeds from hidraw, and nothing short of
denying Steam the hidraw node gates that. That takes root.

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

## A full gamepad protocol

Decided and built 2026-12-05. `kallos_gamepad_v1` is to gamepads what
tablet-v2 is to tablets: kosmos is the only reader of the devices (the udev
rule above makes that true), and a client gets everything through one
interface. The suite's own apps use it; the twin is for everything else.

```
kallos_gamepad_manager_v1                (global, not privileged)
  get_seat(new_id, wl_seat)

kallos_gamepad_seat_v1
  listen(new_id, wl_surface)             this surface may be given pads
  event gamepad(new_id)                  one per pad, now and as they connect

kallos_gamepad_listener_v1               destroy: the surface no longer may

kallos_gamepad_v1                        one physical pad
  description, once, ended by done:
    name, id(bus, vendor, product, version), link, labels, buttons, axes,
    sensor_info, touchpad_info, rumble_info, light_info
  event player(n), battery(percent, state), removed
  event enter(serial, surface), leave(serial)
  event button(button, state), axis(axis, value)
  event sensor(sensor, x, y, z), touch_down / touch_motion / touch_up
  event frame(time_hi, time_lo)          ends one report of the device
  set_rumble, set_trigger_rumble, set_sensors, set_colour
```

The decisions in it:

- **No navigation on the wire.** Buttons are named by position (south,
  east, …) and `labels` says what is printed on them; meaning is the
  client's. `kallos::gamepad::Nav` is the suite's own wrapper (directions
  from the d-pad and left stick with hysteresis, accept and back by
  position, X and Y by label), and hajime is on it unchanged.
- **Values keep what the device measured.** Sticks are -32768..32767 and
  triggers 0..65535: a 16-bit device's values pass as they are, a coarser
  one's are spread with every step kept apart. No dead zone, no smoothing.
  Sensors are integers in units far below a sensor step (µm/s², millidegrees
  per second). `wl_fixed` was rejected: its 1/256 step would cost a 16-bit
  stick seven bits.
- **Input comes in frames** with the device's timestamp, sent as the device
  is read.
- **Focus is per surface, by listener**, with the rules the first protocol
  had: it follows the keyboard onto a listening surface and stays while
  that surface is on screen. All of the seat's pads go to that one surface.
- **Home is not a button here**, nor anything pressed while it is held.
- **kosmos owns the player number** (the first free one as a pad connects,
  told by `player`); a client reads it. Two clients can then never disagree
  about who player one is. Reassigning is to be `kallosctl`'s, then
  Settings'. Colour is a client's while it holds the pad, and reset on
  leave.
- **Requests to a pad are honoured only while it is held**, and undone on
  leave. A rumble lasts at most 5 s per request, so a client that dies
  leaves no pad shaking.

Built: buttons, axes, the d-pad from a hat, identity, labels, focus, frames,
the player number. `kosmos_core::pad_model` is the one place a kernel
driver's quirks end (which of 0x133/0x134 is west, which axes are the right
stick). The reader sends reports to the event loop only while a surface
holds the pads. A headless kosmos has one gamepad, the one `kallosctl pad
<word>` presses, so the test clients have a pad without a device.

Rumble (2026-12-05): `set_rumble` runs the grip motors of a pad that
announces `rumble_info`, which is one with the kernel's evdev rumble that
kosmos may write to — the 8BitDo on its dongle (xpad), not over Bluetooth,
where rumble is in its own HID protocol. Honoured only for the surface
holding the pad, stopped on leave and when the client's object goes, at
most 5 s a request. One model for both routes
(`kosmos_core::pad_rumble`): a surface's request and a game's effect on the
twin both come to "the two motors at these strengths for this long", which
the reader gives the device as one rumble effect it keeps there. Checked by
unit tests and by a hand-run test through real uinput devices (a game's
upload and play on a twin arrive at a stand-in pad, the gate stops them);
and felt on the 8BitDo over its dongle the same day (over Bluetooth it
announces none, as expected).

Pad families (2026-12-05): what the kernel does not carry for a pad is in
its maker's HID protocol, and `kosmos_core::pad_hid` is where those are
written, one `Family` per protocol, as bytes with tests; the reader opens
the pad's hidraw node (through the seat when the udev rule hid it) and
writes them. It is our own code: the bitdo and fwpad tools are not stable
enough to build on (the user's call), though their notes are the source
for the 8BitDo formats. The first family is the 8BitDo in D-input mode over
Bluetooth (2dc8:6012): rumble is output report 5, a percentage per motor,
which the pad runs until told otherwise, so the reader times it. On the
first try seatd refused the node ("Operation not permitted"): Arch's unit
confines it to drm, input and tty devices (`DevicePolicy=strict`), so
`kosmos/data/systemd/seatd-kallos.conf`, a drop-in the installer places,
adds `DeviceAllow=char-hidraw`. A pad with
motors either way announces rumble and its twin offers it. Felt on the pad
once seatd could open the node. Over Bluetooth the pad rumbles more weakly
than on its dongle; 8BitDo's own software shows the same, so it is the
pad's, not ours.

Motion and battery (2026-12-05), the same family: the pad's input report
1 on the hidraw node (34 bytes from firmware 1.03) carries a battery byte
and six 16-bit sensor values after what the kernel reads. `Family::parse`
turns them onto the protocol's axes (the pad's own are (-y, z, -x) of ours,
as SDL found by observation) and into its units (4096 counts to a g; ±2000
degrees a second over 16 bits). `set_sensors` is honoured for the surface
holding the pad and ends with its hold; the reader polls the node only
while a surface wants motion, and otherwise looks at the newest report
every 30 s for the battery, which goes to every client when it changes.
A reading's time is when it was read: the pad sends none over Bluetooth.
At rest face up the accelerometer reads +1 g on y (what the sensor feels,
not which way gravity points); the XML says so now. Checked by unit tests
on made-up reports, then on the pad the same day: it works, at about 100
readings a second while the pad is moved.

A family's extra buttons (2026-12-05): the kernel reports the 8BitDo's
back paddles and the two buttons beside its shoulders under codes that say
nothing (`BTN_C`, `BTN_Z`, the first two `BTN_TRIGGER_HAPPY`), so
`pad_model` names them for that family alone: `paddle_1` (PR), `paddle_2`
(PL), and `left_extra` / `right_extra` (L4, R4), two buttons added to the
protocol for the purpose. From the report's order as SDL reads it, and
confirmed on the pad.

What the kernel already does for a pad (2026-12-05, looked at with a
Switch Pro Controller on USB, driver `nintendo`): a pad whose driver knows
it needs none of our HID code, only reading what the kernel keeps beside
its event node, under the same HID device in sysfs.

- Rumble: the kernel's, as on the dongle.
- Motion: a second event device ("… (IMU)", the accelerometer property),
  the accelerometer on `ABS_X..Z` and the gyroscope on `ABS_RX..RZ`, each
  axis's resolution saying its unit (4096 counts to a g, 14247 to a degree
  a second), about 225 reports a second. `pad_model::Imu` converts;
  Nintendo's driver keeps the pad's own axes ((-y, z, -x) of ours, as SDL
  corrects them), Sony's gives ours. Readings carry the kernel's time for
  the report. It is used in preference to a family's hidraw reports.
- Battery: the power-supply class (`capacity`, or `capacity_level`'s word
  for it), looked at every 30 s.
- Player lamps: the LED class, `…:player-1` to `-4`, root's to write. The
  udev rule hands their `brightness` to the `seat` group, and the reader
  lights lamps one to n for player n when kosmos gives the number.
- The capture button (`BTN_Z` from that driver) is `misc`.

The motion node is not hidden from apps (it is not a joystick to udev), so
a program can still read a pad's motion past kosmos; the twin carries none.
Nothing to light on the 8BitDo: the kernel exposes no LED for it.

Built with the pad connected and confirmed on it the same day, but for
rumble, which the demo could not ask for: it drove the motors from the
trigger axes, and this pad's triggers are buttons (fixed in the demo). The
lamp rule needs the pad plugged in after it is loaded: then the four
`brightness` files are `root:seat`, group-writable, and kosmos is no longer
refused. As player 2 the pad shows lamps one and two.

Reassigning players (2026-12-05): `kallosctl pad player <from> <to>` makes
the pad that is player `from` player `to`, and a pad that was `to` takes
`from`. kallosd relays it (`KIPC_PAD` with `PLAYER_FROM`/`PLAYER_TO` in
place of an action) and kosmos renumbers, tells every client (`player`) and
relights the pads' lamps. kosmos tells the daemon the roster as pads come,
go and are renumbered (a `PAD` command, `roster` then a line per pad), so
`kallosctl pad list` prints it and a player nobody is can be refused.
Nothing is remembered once a pad is unplugged. Checked in the rig with the
injected pad; not yet with two real pads and their lamps.

The N64 layout (2026-12-05, an 8BitDo 64 in Switch mode on USB): it poses
as Nintendo's N64 Controller (057e:2019) and Nintendo's driver takes it, so
rumble, the battery and the lamps are the kernel's. What is ours is the
layout, in `pad_model`, from codes recorded off the pad through its twin:
A is south and B east (as SDL has them, and so that B is "back"); Z and ZR
(`BTN_TL2`, `BTN_TR2`) are the triggers; capture is `misc`; and the four C
buttons (`BTN_SELECT` up, `BTN_X` down, `BTN_Y` left, `BTN_C` right) are
the right stick pushed all the way, which is what Nintendo's own software
and most games make of them (the user's call; C buttons of their own in the
protocol stay a possible addition). Unit-tested, and confirmed on the pad. Its Minus button sends
nothing in this mode (the pad it poses as has none), so there is no select.
Recording a pad's raw codes needs no release: its twin carries them
(`gamepad.virtual` on, no listening surface focused).

Two modes closed out on 2026-12-05. The Switch Pro Controller over
Bluetooth works as on USB (the same kernel driver). The 8BitDo on its 2.4G
dongle has buttons, sticks, triggers and rumble and nothing more: xpad
reports no code for its paddles or L4/R4 (the event node's key bits have
none), and the Xbox protocol it speaks there has no motion and no battery.
Those are that mode's limits, not gaps of ours; Bluetooth is the mode with
everything.

The 8BitDo 64 in its own D-input mode (2dc8:3019, the generic driver),
recorded the same day: the general rules already fit it. A and B are the
first two buttons, Minus is select (it exists here), Z and ZR come as the
brake and gas axes (0 or 255, so analogue triggers that only ever read
empty or full), and the C buttons come twice, as buttons of their own and
as a second stick on Z/RZ thrown to its ends, which is the right stick as
in the N64 layout. One thing was missing: its further centre button is its
eighteenth (`BTN_TRIGGER_HAPPY2`), named `misc` for this pad alone. No
kernel rumble in this mode.

How a pad is connected (2026-12-05): a `link` event in the description,
one of `unknown`, `usb`, `bluetooth`, `wireless_adapter`. kosmos says what
the kernel's bus number says: Bluetooth is certain; a 2.4 GHz dongle is a
USB device to the machine, so a pad behind one is `usb` until a family
comes to know better (none does yet; the 8BitDo reports one id on its
cable and through its dongle). Named `link` because generated client code
has a `Connection` of its own. A pad's mode is deliberately not in the
protocol: in another mode it is another device, and its description
already says what a client needs.

The suite's other apps on the protocol (2026-12-05):

- dromos dropped its own evdev reader (`src/gamepad.rs`) for
  `Platform::enable_pad`: the navigation kallos-lib makes of the pads, plus
  Start from the raw events.
- library had no pad support; a pad now drives its interface as the keys
  it stands for (`gui/mod.rs`, `pad_key`): arrows, Return, Escape, Page Up
  and Down on the shoulders, the menu key on X, space (pick) on Y. The keys
  carry no text, so they type nothing in a field.
- phylax takes the pads on its lock surface (#xy1z): directions move a
  focus ring over the power row and accept presses it. A password is still
  typed.

All three build, and the rig checks that the lock screen holds the pads;
none has been driven with a real pad yet.

Telling a wireless adapter from a cable (2026-12-05), for the 8BitDo
Ultimate 2. Looked at both ways: through its dongle and on its cable the
pad is the same USB device in every attribute (2dc8:310b, the same product
string, version, three interfaces, speed and power) but its serial number,
which is the pad's own on the cable and the dongle's through the dongle —
the serial the dongle also shows while idle, as 2dc8:6013. So the reader
remembers every idle adapter's serial (`pad_hid::is_idle_adapter`; kept in
`$XDG_STATE_HOME/kallos/pad-adapters`, since an adapter is only idle while
its pad is off or on another link) and a pad that turns up with a known
serial is `wireless_adapter`. The one blind spot: a dongle never yet seen
idle is `usb` until it has been. Built; not yet seen to say so.

Switch 2 generation pads (the GameCube controller, 057e:2073): silent
until a start-up sequence is sent over a vendor-specific USB interface
(SDL's `SDL_hidapi_switch2.c` has it), so they need raw USB from kosmos and
a family of their own. Not started.

More paddles (a pad with four on the back): the protocol has `paddle_1` to
`paddle_4` for them, and a mapping is added per family when such a pad is
here to press, not guessed: a wrong mapping is worse than none.

Not built: touchpads, lights, trigger rumble (in the XML, never
announced); the Switch family over Bluetooth, and Switch-mode pads the
kernel's driver does not take; a device timestamp for a family's hidraw
motion and reassigning players; paddles and touchpad
click (no mapping yet); a mapping database for pads the heuristics get
wrong. kosmos's own `Logic` still reads evdev beside the model rather than
through it.

The demo client is `tools/gamepad` (the `kallos-tools` repo, a submodule
at `tools/`: test clients and demo apps, built by hand, never installed):
one panel per pad with who it is, every button and axis it has, where each
stands, and how long the last report took to arrive. `cd tools/gamepad &&
cargo run --release`.

History: upstream's attempt was `inputfd` (2017-2018, never merged): hand
the focused client the device's fd and revoke it on focus loss. It leaves
all decoding to every client, which is what this protocol exists to end.
