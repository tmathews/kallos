# Gamepads in Kallos

kosmos reads every gamepad on the machine and passes it on in two ways:

* **`kallos_gamepad_v1`**, a Wayland protocol for the suite's own apps.
* **A virtual pad** (a twin) for every other app, such as games and Steam.

The protocol sends a whole gamepad to the focused client: buttons, axes,
identity, player number, motion, battery and rumble. For everything else,
kosmos hides the real pad and feeds a uinput copy of it. The copy stops
while kosmos or a suite app is using the pad.

## Terms

| Term | Means |
|---|---|
| evdev | The kernel's input event interface, one node per device |
| joydev | The kernel's older joystick interface |
| HID | Human Interface Device, the USB and Bluetooth protocol pads speak |
| hidraw | Raw access to a HID device's reports, without a kernel driver between |
| uinput | The kernel interface for creating virtual input devices |
| IMU | Inertial measurement unit: a pad's accelerometer and gyroscope |
| VT | Virtual terminal, a text console the seat can switch to |
| Home | The pad's guide button, the one with the maker's logo |
| Twin | The virtual pad kosmos creates in place of a real one |
| Gate | Whether a twin passes input through or holds it at rest |
| Family | One maker's HID protocol, as kosmos speaks it |

## Where the Code Is

| File | What it does |
|---|---|
| `protocols/wayland/kallos-gamepad-v1.xml` | The protocol (the `kallos-protocols` submodule) |
| `kallos-lib/src/gamepad.rs` | Button and axis names, and `Nav` (navigation made from them) |
| `kallos-lib/src/pad.rs` | Navigation actions and key repeat |
| `kallos-lib/src/window/wayland/pad.rs` | The client side |
| `kosmos/src/gamepad_v1.rs` | The server side and pad focus |
| `kosmos/src/pad.rs` | The device reader, routing, and opening pads through the seat |
| `kosmos/src/pad_virtual.rs` | The virtual pad (uinput device) |
| `kosmos/core/src/pad_model.rs` | A device as the protocol describes it; per-driver quirks |
| `kosmos/core/src/pad_twin.rs` | The gate for the virtual pad |
| `kosmos/core/src/pad_rumble.rs` | Rumble, for both the protocol and the virtual pad |
| `kosmos/core/src/pad_hid.rs` | Maker-specific HID protocols (families) |
| `kosmos/core/src/pad.rs` | `Logic`: kosmos's own pad navigation (Home, chords, repeat) |
| `kosmos/data/udev/72-kallos-gamepad.rules` | Hides real pads from apps |
| `kosmos/data/systemd/seatd-kallos.conf` | Lets seatd open hidraw nodes |
| `kallosd/src/bin/kallos-act.rs` | The privileged helper |

## Using Pads in an App

In a kallos-lib app, call `Platform::enable_pad`. It's opt-in, like the
tablet, because a window that binds a pad and ignores it takes the pad away
from the window the user meant to drive.

| Call | Gives |
|---|---|
| `take_pad_events` | The pad events, including key repeats |
| `next_repeat_deadline` | When the next repeat is due |
| `kallos::gamepad::Nav` | Navigation: directions, accept and back by position, X and Y by label |

`Nav` takes directions from the d-pad and the left stick, with hysteresis.
`Interact`'s directional focus already consumes its actions.

Apps already on the protocol:

| App | How it uses the pad |
|---|---|
| hajime | Navigates with `Nav`. Confirmed on a real pad |
| dromos | Navigation from kallos-lib, plus Start from the raw events |
| library | The pad sends the keys it stands for (below) |
| phylax | Takes the pads on its lock surface for the power row |

The library maps the d-pad to arrows, accept to Return and back to Escape.
The shoulders are Page Up and Page Down, X is the menu key, and Y is space
(pick). The keys carry no text, so they don't type into fields.

On phylax's lock surface, directions move a focus ring over the power row and
accept presses it. Passwords are still typed.

dromos, library and phylax build, and the rig checks that the lock screen
holds the pads. None of the three has been driven with a real pad yet.

## The Protocol

```
kallos_gamepad_manager_v1                (global, not privileged)
  get_seat(new_id, wl_seat)

kallos_gamepad_seat_v1
  listen(new_id, wl_surface)             this surface may be given pads
  event gamepad(new_id)                  one per pad, now and as they connect

kallos_gamepad_listener_v1               destroy: the surface stops listening

kallos_gamepad_v1                        one physical pad
  description, once, ended by done:
    name, id(bus, vendor, product, version), link, labels, buttons, axes,
    sensor_info, touchpad_info, rumble_info, light_info
  event player(n), battery(percent, state), removed
  event enter(serial, surface), leave(serial)
  event button(button, state), axis(axis, value)
  event sensor(sensor, x, y, z), touch_down / touch_motion / touch_up
  event frame(time_hi, time_lo)          ends one report from the device
  set_rumble, set_trigger_rumble, set_sensors, set_colour
```

It's built like `kallos-appearance-v1`, the suite's first protocol: the
XML is in the `kallos-protocols` submodule, and `wayland-scanner` generates
both the kallos-lib client and the kosmos server from it. Apps only see
plain values on `Platform`, never the protocol. What a surface shows and
which surface gets input go over Wayland. Commands and system state stay on
the daemon socket.

### Design Rules

| Rule | Why |
|---|---|
| No navigation on the wire | What a button means is up to the client |
| Buttons are named by position | South and east are the same on every pad; `labels` says what's printed |
| Values are exactly what the device measured | No dead zone and no smoothing, so clients decide both |
| Sensor values are integers | `wl_fixed`'s 1/256 step would cost a 16-bit stick seven bits |
| Input comes in frames, sent as read | Each frame carries the device's timestamp, for latency |
| Home isn't in the protocol | kosmos keeps Home and anything pressed while it's held |
| kosmos assigns player numbers | Clients only read them, so two can't disagree on player one |
| Requests last only while the client holds the pad | They're undone on `leave` |
| The pad's mode isn't in the protocol | A pad in another mode is another device |

Sticks are -32768..32767 and triggers 0..65535. A 16-bit device's values
pass unchanged. A coarser device's values are spread out with every step
kept distinct. Sensor units are much finer than a sensor step (µm/s²,
millidegrees per second).

A pad gets the first free player number when it connects, sent with
`player`. Rumble, sensors and colour all need the pad held. A rumble request
lasts at most 5 seconds, so a client that dies doesn't leave a pad shaking.

`link` says how the pad is connected: `unknown`, `usb`, `bluetooth` or
`wireless_adapter`. It's called `link` because generated client code
already has a `Connection` type.

### Pad Focus

Pad focus is separate from keyboard focus. It follows the keyboard onto a
surface that listens for pads. Otherwise it stays with the last listening
surface, as long as that surface is on screen (a window in a shown cell, or
a mapped layer surface). So one window can take typing while the pad drives
another. All of the seat's pads go to that one surface.

| When | Pad focus |
|---|---|
| kosmos's overview or pocket strip is open | kosmos takes the pads |
| The session is locked | Only a lock surface can hold the pads; a Home tap does nothing |
| The session is paused (another VT) | kosmos drops pad input and pad focus |
| The virtual pad is on and the keyboard moves to a non-listening window | Pad focus leaves the last listening surface, so the twin drives the new window |

Nothing is enforced. An app can ignore pad focus and read the device
anyway, and background tools keep working (input recorders, a fighting-game
input display).

## What kosmos Keeps for Itself

Home is kosmos's: a tap, a double tap, and Home held with a face button or
a shoulder (a chord). None of these reach clients or the virtual pad. What
each one does is the binds file's `[pad]` section, which Settings > Bindings
edits; by default a tap toggles home and a double tap opens the overview.

While the overview or pocket strip is open, kosmos navigates with `Logic`.
It handles the Home tap window, chords, held-direction repeat and stick
hysteresis. It also filters out Steam Input's duplicate pads. The right
stick's zoom is kosmos's as well.

These are the latency rules:

* Send input from the read loop as the device is read, not on a frame.
* Carry the device's timestamp, so latency can be measured end to end.
* Send press and release only; clients do their own repeat.
* Only Home waits before deciding (its 250 ms tap window).

kosmos reads the joystick nodes itself because libinput ignores
joysticks. The reader sends reports to the event loop only while a surface
holds the pads.

## Supported Pads

`kosmos_core::pad_model` is where every kernel driver's quirks are handled,
such as which of 0x133/0x134 is west, or which axes are the right stick.
Data the kernel doesn't provide comes from the maker's HID protocol, in
`kosmos_core::pad_hid`. Each protocol is one `Family`, written as bytes with
tests. The reader opens the pad's hidraw node (through the seat when the
udev rule hid it) and writes those bytes.

This is our own code. The `bitdo` and `fwpad` tools aren't stable enough to
build on, but their notes are the source for the 8BitDo formats.

### What the Kernel Provides

When the kernel's driver knows a pad (for example, `nintendo` for a Switch
Pro Controller), kosmos needs no HID code. It reads what the kernel keeps
beside the event node, under the same HID device in sysfs:

| Part | Where it comes from |
|---|---|
| Rumble | evdev force feedback |
| Motion | A second event device named "… (IMU)" |
| Battery | The power-supply class, checked every 30 seconds |
| Player lamps | The LED class, `…:player-1` to `-4` |
| Capture button | `BTN_Z` from this driver, reported as `misc` |

On the IMU device, the accelerometer is on `ABS_X..Z` and the gyroscope on
`ABS_RX..RZ`. Each axis's resolution gives its unit (4096 counts per g,
14247 per degree per second), and `pad_model::Imu` converts it. Readings
carry the kernel's timestamp, at about 225 a second. This is preferred over
a family's hidraw reports.

The battery is `capacity`, or the word in `capacity_level`. The udev rule
gives the lamps' `brightness` files to the `seat` group, and kosmos lights
lamps one to n for player n. The pad must be plugged in after the rule is
loaded.

All of this is confirmed on a Switch Pro Controller except rumble, which
hasn't been felt yet. As player 2 the pad lights lamps one and two. The
8BitDo has no lamps the kernel exposes.

The motion node isn't hidden from apps, because udev doesn't see it as a
joystick. Other programs can still read a pad's motion. The virtual pad
carries no motion.

Nintendo's driver keeps the pad's own axis directions, which are (-y, z, -x)
in ours, as SDL also corrects. Sony's driver uses ours.

### Tested Pads

| Pad | Connection | What works |
|---|---|---|
| 8BitDo Ultimate 2 (2dc8:6012) | Bluetooth, D-input mode | Everything, through the 8BitDo family (below) |
| 8BitDo Ultimate 2 (2dc8:310b) | 2.4 GHz dongle (xpad) | Buttons, sticks, triggers, kernel rumble. No paddles, L4/R4, motion, or battery: the Xbox protocol has none |
| Switch Pro Controller | USB and Bluetooth | Everything, from the kernel (`nintendo` driver). Rumble not yet felt |
| 8BitDo 64 (057e:2019) | USB, Switch mode | Everything from the kernel; N64 layout (below) |
| 8BitDo 64 (2dc8:3019) | D-input mode (generic driver) | Buttons and sticks. No kernel rumble |

#### 8BitDo Family, Bluetooth D-Input Mode

The pad is 2dc8:6012.

* Rumble is output report 5, a percentage per motor.
* The pad rumbles until told otherwise, so the reader times it.
* It rumbles more weakly than on its dongle, as with 8BitDo's own software.
* Input report 1 on the hidraw node (34 bytes from firmware 1.03) carries a
  battery byte and six 16-bit sensor values after what the kernel reads.
* A reading's time is when it was read, since the pad sends no timestamp
  over Bluetooth.

`Family::parse` maps the sensor values onto our axes and units. The pad's
axes are (-y, z, -x) of ours, as SDL found. The units are 4096 counts per g,
and ±2000 degrees per second over 16 bits. At rest face up, the
accelerometer reads +1 g on y: what the sensor feels, not the direction of
gravity. The XML says so.

The reader polls the node only while a surface wants motion, about 100
readings a second while the pad moves. Otherwise it reads the newest report
every 30 seconds for the battery, which goes to every client when it
changes.

The kernel reports the extra buttons under meaningless codes (`BTN_C`,
`BTN_Z`, the first two `BTN_TRIGGER_HAPPY`). So `pad_model` names them for
this family:

| Button | Name |
|---|---|
| PR | `paddle_1` |
| PL | `paddle_2` |
| L4 | `left_extra` |
| R4 | `right_extra` |

#### 8BitDo 64 in Switch Mode

It poses as Nintendo's N64 Controller, so the kernel handles rumble, battery
and lamps. The layout is ours:

* A is south and B is east, as in SDL, so B is back.
* Z and ZR (`BTN_TL2`, `BTN_TR2`) are the triggers. Capture is `misc`.
* Minus sends nothing in this mode (the N64 pad has none), so there's no
  select.

The C buttons are the right stick pushed fully, as Nintendo's software and
most games treat them. `BTN_SELECT` is up, `BTN_X` down, `BTN_Y` left and
`BTN_C` right. Separate C buttons could be added to the protocol later.

#### 8BitDo 64 in D-Input Mode

It fits the general rules: A and B are the first two buttons, and Minus is
select. Z and ZR arrive as the brake and gas axes, reading only 0 or 255.

The C buttons arrive twice: as buttons, and as a second stick on Z/RZ pushed
to its ends. That stick is the right stick, as in the N64 layout. Its
further centre button (`BTN_TRIGGER_HAPPY2`) is named `misc` for this pad
only.

### Telling a Dongle From a Cable

kosmos sets `link` from the kernel's bus number. Bluetooth is certain, but a
2.4 GHz dongle looks like any USB device.

The 8BitDo Ultimate 2 is the same USB device (2dc8:310b) through its dongle
and on its cable, except for the serial number. On the cable it's the pad's,
and through the dongle it's the dongle's. While idle, the dongle shows that
same serial as 2dc8:6013.

So the reader remembers each idle adapter's serial
(`pad_hid::is_idle_adapter`, stored in
`$XDG_STATE_HOME/kallos/pad-adapters`). A pad with a known serial is
`wireless_adapter`, and a dongle never seen idle reports `usb`. This is
built but not yet seen working.

### Rumble

`set_rumble` drives the grip motors of a pad that announces `rumble_info`.
That's a pad with kernel rumble kosmos may write to, or a family with
motors. `kosmos_core::pad_rumble` serves both the protocol and the virtual
pad. Each request becomes "the two motors at these strengths for this long",
which the reader gives the device as one effect.

Rumble stops on `leave` and when the client's object is destroyed. This is
confirmed by unit tests, by a hand-run test through real uinput devices, and
on the 8BitDo over its dongle and over Bluetooth.

### Players

```sh
kallosctl pad player 2 1
```

That makes player 2 into player 1, and the pad that was player 1 becomes
player 2. kallosd relays it (`KIPC_PAD` with `PLAYER_FROM`/`PLAYER_TO`).
kosmos renumbers, tells every client, and relights the lamps.

`kallosctl pad list` prints the roster. kosmos sends it to the daemon as
pads come and go (a `PAD` command: `roster`, then a line per pad). A player
number nobody has is refused. Nothing is remembered once a pad is unplugged.
This is tested in the rig with the injected pad, not yet with two real pads.

A client may set a pad's colour while it holds the pad. It's reset on
`leave`.

## A Gated Virtual Pad

Most apps don't speak the protocol, so kosmos gives them a virtual pad
instead of the real one:

1. A udev rule hides the real pad from apps.
2. kosmos opens the real pad through the seat session and grabs it.
3. It creates a uinput twin with the same identity, name, buttons and axes,
   so a game's mapping for the pad fits the twin.
4. The reader thread copies each event to the twin as it reads it.
5. While the gate is closed, the twin is at rest: buttons up, sticks
   centred, triggers released.

The gate is closed while any of these hold:

* The overview or pocket strip is open.
* A surface holds pad focus.
* The session is locked.
* Home is down.

Home never reaches a twin. When the gate opens, sticks jump to where they
are, but a button already held stays up until pressed again.

kosmos gates the flow instead of connecting and disconnecting the twin,
because games handle hotplug badly and Steam re-wraps every new device.

When no rule is installed, kosmos reads the pad ungrabbed, with no twin.

### The udev Rule

`kosmos/data/udev/72-kallos-gamepad.rules` is installed to
`/etc/udev/rules.d` by `scripts/install.sh`.

> [!WARNING]
> While the rule is installed, no app sees a real pad on any other desktop
> on this machine either. Turn the virtual pad off to give them back.

| Node | What the rule does |
|---|---|
| A real joystick's evdev and joydev nodes | Takes them from the seat's user (no uaccess ACL, mode 0600) |
| A gamepad's hidraw node | Hides it the same way |
| A pad's vendor interface, a keyboard's raw HID | Leaves them open |
| Joystick-tagged nodes of keyboards and macropads | Hides them; kosmos gets its devices from libinput, unaffected |
| uinput devices (the twins, Steam Input's pads) | Leaves them alone |
| `/dev/uinput` | Opens it to the seat's user, as Steam's own rule does |

A hidraw node is a gamepad's when its HID descriptor has an application
collection for a joystick or game pad (`kallos-act hid-is-gamepad`). The
open vendor interface is where `bitdo` configures and flashes the 8BitDo.
The open raw HID interface is what `fwpad` uses with QMK keyboards.

The rule hides nothing while `/run/kallos/pads-released` exists. `/run` is
empty at boot, so pads start hidden.

The hidraw node matters because SDL prefers it. Over Bluetooth, a game
opened `/dev/hidraw18` instead of the twin. While a pad is hidden, apps lose
what only that node carries: gyro, a DualSense's touchpad and lights, and
rumble the kernel driver lacks.

seatd needs `kosmos/data/systemd/seatd-kallos.conf` (placed by the
installer) to open hidraw nodes. It adds `DeviceAllow=char-hidraw`, because
Arch's seatd unit only allows drm, input and tty devices
(`DevicePolicy=strict`).

### Turning It Off

```sh
kallosctl input gamepad.virtual off
```

That gives apps every node of the real pads back, with no twins. The
setting is `gamepad.virtual` in the `input` file. It's on by default and
changes live. Turn it off for tools that talk to the pad directly (`bitdo
test`, `bitdo rumble` over Bluetooth).

When the setting changes, and when kosmos starts on hardware, kosmos has
`kallos-act` create or remove `/run/kallos/pads-released`. The helper then
sends udev a `change` event for each pad node. The reader lets go of the
pad, or takes it back.

Programs already running don't follow the switch, so restart them. SDL only
acts on `add` and `remove` events, so it sees the twin go but never learns
the real pad is now available. The helper still sends `change` on purpose:
that's what really happened, and a fake `add` would make apps list the pad
twice.

A program that had the pad's hidraw node open when it was hidden again keeps
it, past the gate, until it closes it.

### What Crosses the Twin

* Buttons, sticks and triggers.
* Rumble, when the real pad has kernel rumble. A game's effects on the twin
  run the real motors, and closing the gate stops them.
* Not carried: gyro, touchpads, LEDs, and rumble only the hidraw node offers.

### Sessions

| Session | What happens |
|---|---|
| A VT switch | The pads are revoked with the seat; twins are removed and created again on return. Confirmed |
| A nested kosmos | It can't open a hidden pad; it reads the twin like any app, only while its window has focus |
| A headless kosmos | It opens no device, so a test never acts on the machine's pads |
| The greeter's kosmos | It has its own seat session and reads the pad the same way. Untested |

### Confirmed

* After a reboot with the rule installed, only the Bluetooth pad's hidraw
  node (of 19) went to mode 0600 with no ACL.
* The macropad, the Moonlander and the 8BitDo dongle's vendor interface kept
  their access.
* kosmos opened the pad through the seat and made its twin.
* The switch: off released the pad (`bitdo test` read it), and on hid it
  again.
* A game (SDL3) over Bluetooth opened the twin, and the gate held.
* Steam runs with the rule and sees the twin as an Xbox controller.
* Not yet: a game under Steam Input, end to end.

`udevadm test` can't show the rule working, because it doesn't run the
rule's `PROGRAM`.

### kallos-act, the Privileged Helper

`kallosd/src/bin/kallos-act.rs` runs, as root, what a component can't get
from logind, udisks or a udev rule. It was built for the pads but is meant
for later uses too. It uses only std.

* Each action is a fixed word (`pads release`, `pads hide`).
* Nothing takes a command line.
* It logs who asked to the journal (`-t kallos-act`).
* It runs through pkexec.
* Call it with `kallos::act::run` (kallos-lib). It blocks, so call it off
  the event loop.

`kallosd/data/polkit/org.kallos.act.policy` has one polkit action per helper
action, matched on the first argument. So each action decides who may run it
and whether a password is needed. `pads` is allowed without a prompt for the
user at the active local session. Releasing only gives back what every
desktop gives by default.

An action that prompts would need a polkit agent in the session, and Kallos
has none yet. The policy is installed only when the bin directory is owned
by root, as with sentinel's.

## Testing

| Tool | Checks |
|---|---|
| `kosmos/apps/pad-client` | The protocol on the wire (description, focus) |
| `scripts/rig.sh verify` | End to end: the overlay and the lock screen taking an injected pad |
| `kallosctl pad <word>` | Injects a press, relayed by kallosd to kosmos |
| `tools/gamepad` | Every button and axis of each pad, and each report's delay |
| `kosmos/core/examples/pad-latency.rs` | The virtual pad's latency (below) |

```sh
kosmos/scripts/apps-check.sh pad-client
```

That runs the pad client against a headless kosmos. A headless kosmos has
exactly one gamepad, the injected one, so test clients have a pad without a
device. A fake uinput pad isn't used, because Steam on this machine would
see it.

```sh
cd tools/gamepad && cargo run --release
```

That opens one panel per pad. `tools/gamepad` lives in the `kallos-tools`
submodule and is never installed.

Recording a pad's raw codes needs no release, because the twin carries them.
Keep `gamepad.virtual` on with no listening surface focused.

## Known Limits

Games that don't speak the protocol keep reading the pad while the overview
is open, so one press could act in both. To prevent this, kosmos takes the
keyboard off the window while its overview or pocket strip is open, and
gives it back on close. It never takes it off an overlay or the lock screen.

SDL ignores the pad without keyboard focus, so most games stop. A game that
enables SDL's background events, or reads the device without SDL, isn't
quieted. A Proton game is quieted only if it stops on losing focus itself.
The virtual pad's gate covers the rest.

Steam also reads Home as its Guide button. Only an exclusive grab would stop
that, and a grab takes the pad away from games entirely.

Strict enforcement isn't planned. Handing the device to the focused app and
revoking it on focus loss breaks every existing game.

## Not Built Yet

* Touchpads, lights and trigger rumble (in the XML, never announced).
* The Switch family over Bluetooth.
* Switch-mode pads the kernel's driver doesn't take.
* Switch 2 pads, such as the GameCube controller (057e:2073).
* More paddles: the protocol has `paddle_1` to `paddle_4`.
* Touchpad click.
* A device timestamp for a family's hidraw motion.
* A mapping database for pads the heuristics get wrong.
* A HID-level twin (uhid) for what only hidraw carries.
* kosmos's own `Logic` reading through `pad_model` instead of evdev beside it.

Switch 2 pads stay silent until a start-up sequence is sent over a
vendor-specific USB interface (SDL's `SDL_hidapi_switch2.c` has it). They
need raw USB from kosmos and a family of their own.

Paddle mappings are added per family once such a pad is here to test,
because a wrong mapping is worse than none.

## Open Questions

* Does taking the keyboard away during the overview quiet real games? Only a
  test client has checked it.
* Does it annoy windows that pause or mute when they lose the keyboard?
* What is the end-to-end latency, using the frame timestamps?
* Has any Wayland gamepad protocol landed upstream?

## Background

### Why kosmos Owns the Pads

kallosd used to read the pads and broadcast navigation actions to every
subscriber, and each subscriber guessed whether its own UI was showing. That
was focus routing rebuilt by hand, and an ordinary app got no pad navigation
without a daemon connection.

kosmos already knows focus, lock state and idle activity, and it is the
input authority. Moving the pads there also:

* removes input's dependency on kallosd's event loop (D-Bus, audio, Wi-Fi),
* removes the PAD ON/OFF handshake, the idle-activity relay and the
  broadcast,
* gives the greeter pad input, since it has no kallosd.

Games read the pad themselves (SDL, Steam Input), and the protocol never
proxies or grabs input for them. A 1000 Hz controller stays as fast as it
is.

The first protocol, `kallos_pad_v1`, sent ten navigation actions (up, down,
left, right, accept, back, prev, next, x, y). `kallos_gamepad_v1` replaced
it so that clients get the whole device and decide what it means.

### The Virtual Pad's Latency

`kosmos/core/examples/pad-latency.rs` measures it: an evdev read on a
dedicated thread, a uinput write, and a second reader. The proxy adds one
thread wake-up:

| Source | Load | Median | p99 | Worst |
|---|---|---|---|---|
| Synthetic, 250 Hz | Idle | 73 µs | 131 µs | 290 µs |
| Synthetic, 1000 Hz | Idle | 11 µs | not recorded | not recorded |
| Synthetic | All 16 cores busy | 7 µs | 37 µs (p99.9: 0.7 ms) | 3 ms |
| 8BitDo Ultimate 2, 6276 reports in 15 s | Idle | 73 µs | 114 µs | 236 µs |

That's far below a 4 ms pad poll. Under full load, realtime priority could
fix the tail, but the user session refuses it (`RLIMIT_RTPRIO` is 0). The
tail isn't treated as a blocker. If it shows up in real use, try thread
priority or core affinity.

### Why a udev Rule, Not a Grab

The first virtual pad grabbed each real pad, and it failed with the first
game it tried. The grabbed pad was still listed, silent, before its twin.
The game (SDL3, which takes the first pad it finds, like many games) opened
it.

#### How Steam Input Hides Pads

Steam Input doesn't hide the pad. It sets
`SDL_GAMECONTROLLER_IGNORE_DEVICES` (a VID/PID list) in the game's
environment. SDL then drops those devices from both its joystick API and its
HIDAPI drivers, and Proton's winebus honours the same variable.
`SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD` lets Steam's own virtual
pad (28de:11ff) through.

A game that reads evdev or hidraw without SDL sees both pads, which is where
double-input reports come from. Steam reads the pad over hidraw, which its
`60-steam-input.rules` opens to the user. Steam is closed source, so this
comes from SDL, Proton and Valve's docs.

#### How InputPlumber and Handheld Daemon Hide Pads

They hide it as root (InputPlumber 0.85.0, `src/udev/mod.rs`, after HHD's
`hide.py`). They grab the evdev node (`EVIOCGRAB`) and write udev rules at
runtime to `/run/udev/rules.d`. Those rules set the evdev, js and hidraw
nodes to mode 000, group root, without uaccess. Then they unlink the node
and recreate it with `mknod`.

hidraw has no grab, so a descriptor opened before hiding keeps working.
Steam winning that race at boot leaves a dead player 1. A crash leaves the
pad hidden until the next start, and rules keyed on `hidrawN` went stale
across suspend. Their virtual pad is uinput (an Xbox pad, with rumble) or
uhid (for gyro and touch), with the emulated pad's identity rather than the
real one's.

#### What That Means Here

Hiding a pad from an SDL game needs no privilege. But a game run by Steam
reads Steam's pad, which Steam feeds from hidraw. Only denying Steam the
hidraw node gates that, and that needs root.

Upstream Wayland tried `inputfd` (2017 to 2018, never merged): hand the
focused client the device's fd and revoke it on focus loss. That leaves all
decoding to every client, which is what this protocol exists to avoid.
