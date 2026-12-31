#!/usr/bin/env bash
# Install Kallos — the six binaries plus the data files that are still live.
# Nothing else.
#
# share/kallos holds only the cursor theme and the wallpapers: hajime and the
# apps bake their icons, fonts and shaders in with include_bytes!. The portal
# and systemd files live in kallosd/data/ because they are kallosd's contract;
# phylax's greetd and PAM files are the same story for the greeter.
#
# This script only COPIES. Everything it installs is built by
# scripts/build.sh beforehand — deliberately, so cargo never runs under the
# sudo a system prefix needs.
#
# Usage:
#   scripts/install.sh [debug|release]      # default: release
#   PREFIX=$HOME/.local scripts/install.sh  # user prefix (no sudo)
#   DESTDIR=/tmp/stage scripts/install.sh   # staged install (packaging)
#   KWM_SRC=<path>                          # where the compositor tree lives
#   APPS=1                                  # also install torrential/techne/dromos/pinax,
#                                           # and sentinel when its tree is here
#   ONLY="a b"                              # just these binaries, and only the data
#                                           # files that belong to them (kallosd's
#                                           # portal/units/rules, phylax's PAM and
#                                           # greetd files, kosmos's cursors and
#                                           # wallpapers)
#   KALLOS_PENDING=<file>                   # append the follow-ups here rather
#                                           # than printing them (./dev's summary)
# System prefixes (the default /usr/local) need write access — run under sudo.
set -euo pipefail

cfg="${1:-release}"
prefix="${PREFIX:-/usr/local}"
destdir="${DESTDIR:-}"

root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/scripts/lib/out.sh"
. "$root/scripts/lib/detect.sh"
kosmos_src="${KWM_SRC:-$root/kosmos}"
kosmos_bin="$kosmos_src/target/$cfg/kosmos"

# name -> built path. The Rust crates come from their own crate target dirs.
crates=(kallosd kallosctl hajime phylax yggdrasil)

# APPS=1 adds the four opt-in apps, exactly as scripts/build.sh does — build
# and install must agree or the preflight below fails on binaries that were
# never asked for. Besides the binary an app brings only its launcher entry
# (below): its icons and shaders are include_bytes!'d.
[ "${APPS:-0}" = 1 ] && crates+=(torrential techne dromos pinax) || true

# sentinel, the assistant: an app under APPS=1 when its tree is here (see
# scripts/build.sh). Besides its binary it brings a
# systemd user unit, installed below and never enabled here: whether the
# assistant runs is the user's choice, and it needs its settings first.
sentinel=0
[ "${APPS:-0}" = 1 ] && [ -f "$root/sentinel/Cargo.toml" ] && { crates+=(sentinel); sentinel=1; } || true

# A named subset (./dev install <name>...) replaces the set above outright, and
# want() is what gates each data file below on the binary it belongs to — so
# installing just an app touches nothing in /etc.
if [ -n "${ONLY:-}" ]; then
	crates=()
	sentinel=0
	for c in $ONLY; do
		case "$c" in
			kosmos) ;;
			sentinel) crates+=(sentinel); sentinel=1 ;;
			*) crates+=("$c") ;;
		esac
	done
fi
want() { [ -z "${ONLY:-}" ] || [[ " $ONLY " == *" $1 "* ]]; }

# Pre-flight: everything must already be built.
missing=0
for c in "${crates[@]+"${crates[@]}"}"; do
	[ -x "$root/$c/target/$cfg/$c" ] || { err "missing $root/$c/target/$cfg/$c"; missing=1; }
done
[ "$sentinel" = 0 ] || [ -x "$root/sentinel/target/$cfg/sentinel-act" ] || { err "missing $root/sentinel/target/$cfg/sentinel-act"; missing=1; }
! want kallosd || [ -x "$root/kallosd/target/$cfg/kallos-act" ] || { err "missing $root/kallosd/target/$cfg/kallos-act"; missing=1; }
! want kosmos || [ -x "$kosmos_bin" ] || { err "missing $kosmos_bin (the compositor)"; missing=1; }
[ "$missing" -eq 0 ] || die "build first: scripts/build.sh $cfg"

# What has to happen before a changed file takes effect — a reload, a restart.
# Only for a file this run actually changed, and said once at the end (or in
# ./dev's summary) rather than mid-copy, where it scrolled past on every run.
pending=()
later() { pending+=("$1	$2"); }
# Whether $1 differs from what is installed at $2, i.e. whether installing it
# changes anything.
differs() { ! cmp -s "$1" "$2"; }

bindir="$destdir$prefix/bin"
# Asked before anything is copied: the default wallpaper is for a first install.
first_install=1
[ ! -e "$bindir/kosmos" ] || first_install=0
portaldir="$destdir$prefix/share/xdg-desktop-portal"
systemduserdir="$destdir$prefix/share/systemd/user"

hdr "binaries — $cfg -> ${destdir:+$destdir (staged) }$prefix"

# Binaries -> bin/. No rpath fixup: they link only system shared libs, all on
# the default loader path.
# kallosd resolves `kosmos` and `hajime` as SIBLINGS of itself (spawn::sibling),
# which is why all five land in one directory and `kallosd --wm --overlay`
# needs no paths.
install -d "$bindir"
if want kosmos; then
	install -m755 "$kosmos_bin" "$bindir/kosmos"
	ok "bin/kosmos"
	# kosmos-ng was the Smithay port's name while the C kosmos was still here
	# (until 2026-11-28); it is kosmos now, and a leftover binary would only be
	# a stale copy for someone to run by mistake.
	if [ -e "$bindir/kosmos-ng" ]; then
		rm -f "$bindir/kosmos-ng"
		ok "bin/kosmos-ng removed (it is bin/kosmos now)"
	fi
fi
for c in "${crates[@]+"${crates[@]}"}"; do
	install -m755 "$root/$c/target/$cfg/$c" "$bindir/$c"
	ok "bin/$c"
done
# Launcher entries: a program that ships data/<name>.desktop.in gets one,
# named after its Wayland app id so the launcher ties its windows to it. No
# Icon line yet -- hajime draws a letter in its place. No follow-up: kallosd
# watches the applications folders and picks up a change itself.
appdir="$destdir$prefix/share/applications"
for c in "${crates[@]+"${crates[@]}"}"; do
	src="$root/$c/data/$c.desktop.in"
	[ -f "$src" ] || continue
	install -d "$appdir"
	sed "s|@bindir@|$prefix/bin|g" "$src" >"$appdir/$c.desktop"
	chmod 644 "$appdir/$c.desktop"
	ok "share/applications/$c.desktop"
done

if want kallosd; then
	# The suite's privileged helper (kallosd/src/bin/kallos-act.rs), and the
	# polkit policy that says who may run which of its actions. Only for a
	# root-owned bin directory -- a policy naming a program the user can rewrite
	# would be a way to root -- and the policy goes where polkit reads,
	# /usr/share/polkit-1/actions, whatever the prefix.
	install -m755 "$root/kallosd/target/$cfg/kallos-act" "$bindir/kallos-act"
	ok "bin/kallos-act"
	polkitdir="$destdir/usr/share/polkit-1/actions"
	if [ -n "$destdir" ] || { [ "$(stat -c %u "$bindir")" = 0 ] && [ -w "$polkitdir" ]; }; then
		install -d "$polkitdir"
		sed "s|@BINDIR@|$prefix/bin|" "$root/kallosd/data/polkit/org.kallos.act.policy" >"$polkitdir/org.kallos.act.policy"
		chmod 644 "$polkitdir/org.kallos.act.policy"
		ok "/usr/share/polkit-1/actions/org.kallos.act.policy"
	elif [ "$(stat -c %u "$bindir")" != 0 ]; then
		skip "kallos-act's polkit policy: $bindir is not root's (it would be a way to root) -- gamepad.virtual off cannot give the pads back"
	else
		warn "kallos-act's polkit policy not installed (no write access to $polkitdir) -- gamepad.virtual off cannot give the pads back"
	fi
fi

if want kallosd; then
	# xdg-desktop-portal integration for kallosd's Settings backend. The
	# `[preferred]` entry in kallos-portals.conf must stay the LIST `kallos;gtk;` —
	# naming us alone strips every GNOME namespace from sandboxed apps.
	install -d "$portaldir/portals"
	install -m644 "$root/kallosd/data/portal/kallos.portal" "$portaldir/portals/kallos.portal"
	install -m644 "$root/kallosd/data/portal/kallos-portals.conf" "$portaldir/kallos-portals.conf"
	ok "share/xdg-desktop-portal/"
	# xdg-desktop-portal loads *.portal from XDG_DATA_HOME before XDG_DATA_DIRS
	# and skips later files of the same name, so an old per-user kallos.portal
	# hides this one (a Settings-only copy there sent the eye-dropper to wlr).
	user_portal="${XDG_DATA_HOME:-$HOME/.local/share}/xdg-desktop-portal/portals/kallos.portal"
	if [ -z "$destdir" ] && [ -e "$user_portal" ] && differs "$root/kallosd/data/portal/kallos.portal" "$user_portal"; then
		todo "$user_portal shadows the installed kallos.portal"
		note "remove it, then: systemctl --user restart xdg-desktop-portal"
	fi
	# A portals.conf of the user's own is theirs to keep, but it replaces ours
	# whole, so say that it is in force. Under sudo, ~ is root's.
	user_home=$(getent passwd "${SUDO_USER:-$USER}" | cut -d: -f6)
	for f in kallos-portals.conf portals.conf; do
		conf="$user_home/.config/xdg-desktop-portal/$f"
		if [ -z "$destdir" ] && [ -e "$conf" ]; then
			warn "$conf replaces Kallos's portal choices (file picker, screen sharing)"
			note "to use Kallos's, move it away, then: systemctl --user restart xdg-desktop-portal"
			break
		fi
	done
fi

if want yggdrasil; then
	# yggdrasil as the desktop's file chooser: what tells xdg-desktop-portal of
	# it, and what lets D-Bus start it. Removing these files (or the program)
	# leaves the choice to the next picker installed.
	install -d "$portaldir/portals" "$destdir$prefix/share/dbus-1/services" "$systemduserdir"
	install -m644 "$root/yggdrasil/data/yggdrasil.portal" "$portaldir/portals/yggdrasil.portal"
	unit="$systemduserdir/yggdrasil-portal.service"
	tmp=$(mktemp)
	sed "s|@bindir@|$prefix/bin|" "$root/yggdrasil/data/yggdrasil-portal.service.in" >"$tmp"
	service="$destdir$prefix/share/dbus-1/services/org.freedesktop.impl.portal.desktop.yggdrasil.service"
	tmp2=$(mktemp)
	sed "s|@bindir@|$prefix/bin|" "$root/yggdrasil/data/org.freedesktop.impl.portal.desktop.yggdrasil.service.in" >"$tmp2"
	# D-Bus is told by hand: it outlives a session, and does not watch a
	# services folder that was not there when it started.
	if [ -z "$destdir" ] && { differs "$tmp" "$unit" || differs "$tmp2" "$service"; }; then
		later "the session has not seen yggdrasil's file chooser" \
			"systemctl --user daemon-reload && busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig && systemctl --user restart xdg-desktop-portal"
	fi
	install -m644 "$tmp" "$unit"
	install -m644 "$tmp2" "$service"
	rm -f "$tmp" "$tmp2"
	ok "yggdrasil's file chooser (portal, D-Bus and systemd files)"
fi

if want kosmos; then
	# The default cursor theme: GNOME's SVG Adwaita (GPL-2.0-or-later, see its
	# README), read by kosmos from $prefix/share/kallos/cursors (kallos::cursors).
	# Replaced whole so a shape removed upstream does not linger. -P keeps the
	# aliases as the symlinks they are.
	cursordir="$destdir$prefix/share/kallos/cursors"
	install -d "$cursordir"
	rm -rf "$cursordir/Adwaita"
	cp -RP --no-preserve=ownership "$root/kosmos/data/cursors/Adwaita" "$cursordir/Adwaita"
	chmod -R u=rwX,go=rX "$cursordir/Adwaita"
	ok "share/kallos/cursors/Adwaita"

	# The wallpapers that come with Kallos, one folder per credit group. Each
	# group is replaced whole, like the cursors; anything else there is kept.
	wallsrc="$root/wallpapers"
	walldir="$prefix/share/kallos/wallpapers"
	default_wall="$walldir/nasa-iss/philippine-sea-sunrise.jpg"
	if [ -f "$wallsrc/CREDITS.md" ]; then
		install -d "$destdir$walldir"
		for group in "$wallsrc"/*/; do
			name=$(basename "$group")
			rm -rf "$destdir$walldir/$name"
			cp -R --no-preserve=ownership "$group" "$destdir$walldir/$name"
			chmod -R u=rwX,go=rX "$destdir$walldir/$name"
		done
		install -m644 "$wallsrc/CREDITS.md" "$destdir$walldir/CREDITS.md"
		ok "share/kallos/wallpapers/"
	else
		warn "wallpapers not installed: the wallpapers submodule is not checked out"
	fi

	# A first install starts with a wallpaper, and no later one touches it: having
	# none is a choice too. First means no compositor here and no settings file,
	# so a reinstall over kept settings is not one. Under sudo the settings are
	# the invoking user's, so they are written as that user, never as root.
	as_user=()
	conf_home="${XDG_CONFIG_HOME:-}"
	if [ "$EUID" = 0 ] && [ -n "${SUDO_USER:-}" ]; then
		as_user=(runuser -u "$SUDO_USER" --)
		conf_user="$SUDO_USER"
	else
		conf_user=$(id -un)
	fi
	if [ "${conf_home#/}" = "$conf_home" ]; then
		if [ "${#as_user[@]}" -gt 0 ]; then
			conf_home="$(getent passwd "$conf_user" | cut -d: -f6)/.config"
		else
			conf_home="$HOME/.config"
		fi
	fi
	settings="$conf_home/kallos/settings"
	if [ "$first_install" = 1 ] && [ -z "$destdir" ] && [ "$conf_user" != root ] && [ -f "$default_wall" ]; then
		# noclobber: a settings file that is already there is never written to.
		"${as_user[@]+"${as_user[@]}"}" bash -c '
			[ ! -e "$1" ] || exit 3
			mkdir -p "$(dirname "$1")" && set -C && printf "wallpaper = %s\n" "$2" >"$1"
		' _ "$settings" "$default_wall" && rc=0 || rc=$?
		case "$rc" in
			0) ok "wallpaper = $default_wall (first install)" ;;
			3) ;;
			*) warn "the default wallpaper was not set in $settings" ;;
		esac
	fi
fi

if want kallosd; then
	# systemd user unit: the session target kallosd starts once the compositor
	# registers (activating graphical-session.target, so xdg-desktop-portal can
	# run). $prefix/share is on systemd's user-unit search path for both prefixes.
	# A running user manager needs `systemctl --user daemon-reload` to see a freshly
	# installed unit; a fresh login picks it up automatically.
	install -d "$systemduserdir"
	target_src="$root/kallosd/data/systemd/kallos-session.target"
	[ -n "$destdir" ] || ! differs "$target_src" "$systemduserdir/kallos-session.target" ||
		later "the user manager has not seen the new kallos-session.target" "systemctl --user daemon-reload"
	install -m644 "$target_src" "$systemduserdir/kallos-session.target"
	ok "share/systemd/user/kallos-session.target"
fi

# sentinel's user unit, pointing at the binary just installed. Not enabled:
# the follow-up says how, once settings exist.
if [ "$sentinel" = 1 ]; then
	unit="$systemduserdir/sentinel.service"
	tmp=$(mktemp)
	sed "s|^ExecStart=.*|ExecStart=$prefix/bin/sentinel serve|" "$root/sentinel/config/sentinel.service" >"$tmp"
	if [ -z "$destdir" ] && differs "$tmp" "$unit"; then
		# One command for a first install and an update alike: restart
		# starts it if it was not running. Settings come first, though.
		later "sentinel runs once enabled, with your Gemini key in ~/.config/kallos/sentinel/settings.toml (example: $root/sentinel/config/settings.toml)" \
			"systemctl --user daemon-reload && systemctl --user enable sentinel && systemctl --user restart sentinel"
	fi
	install -m644 "$tmp" "$unit"
	rm -f "$tmp"
	ok "share/systemd/user/sentinel.service"

	# The guarded-actions helper, and the polkit policy that lets it run for
	# the active local user (no password: the confirmation is the user's /yes
	# in Sentinel). Only for a root-owned bin directory -- a policy naming a
	# program the user can rewrite would be a way to root -- and the policy
	# goes where polkit reads, /usr/share/polkit-1/actions, whatever the
	# prefix (as PAM's file goes to /etc).
	install -m755 "$root/sentinel/target/$cfg/sentinel-act" "$bindir/sentinel-act"
	ok "bin/sentinel-act"
	polkitdir="$destdir/usr/share/polkit-1/actions"
	if [ -n "$destdir" ] || { [ "$(stat -c %u "$bindir")" = 0 ] && [ -w "$polkitdir" ]; }; then
		install -d "$polkitdir"
		sed "s|@BINDIR@|$prefix/bin|" "$root/sentinel/config/org.kallos.sentinel.policy" >"$polkitdir/org.kallos.sentinel.policy"
		chmod 644 "$polkitdir/org.kallos.sentinel.policy"
		ok "/usr/share/polkit-1/actions/org.kallos.sentinel.policy"
	elif [ "$(stat -c %u "$bindir")" != 0 ]; then
		skip "sentinel's guarded actions: $bindir is not root's, so no polkit policy (it would be a way to root)"
	else
		warn "sentinel's polkit policy not installed (no write access to $polkitdir) -- guarded actions will be refused"
	fi
	# A unit of the user's own in ~/.config/systemd/user wins over this one.
	# Under sudo, ~ is root's: look in the invoking user's home instead.
	user_home=$(getent passwd "${SUDO_USER:-$USER}" | cut -d: -f6)
	if [ -z "$destdir" ] && [ -n "$user_home" ] && [ -e "$user_home/.config/systemd/user/sentinel.service" ]; then
		warn "$user_home/.config/systemd/user/sentinel.service overrides the unit just installed"
		note "remove it to run $prefix/bin/sentinel: rm ~/.config/systemd/user/sentinel.service"
	fi
fi

if want phylax; then
	# PAM service for `phylax --lock`. Under /etc, never $prefix: PAM reads only
	# /etc/pam.d, so a user-prefix install cannot place it and says so — the
	# locker then fails every password until it is installed by hand.
	pamdir="$destdir/etc/pam.d"
	if [ -d "$pamdir" ] && [ -w "$pamdir" ] || [ -n "$destdir" ]; then
		install -d "$pamdir"
		install -m644 "$root/phylax/data/pam/phylax" "$pamdir/phylax"
		ok "/etc/pam.d/phylax"
		# greetd's greeter-session service, which Arch's package does not ship.
		install -m644 "$root/phylax/data/pam/greetd-greeter" "$pamdir/greetd-greeter"
		ok "/etc/pam.d/greetd-greeter"
	else
		warn "/etc/pam.d/phylax not installed (no write access) — phylax --lock needs it"
		note "sudo install -m644 $root/phylax/data/pam/phylax /etc/pam.d/phylax"
	fi

	# The login screen under greetd: the greeter session script beside the
	# binaries (greetd's PATH finds it), and a config.toml only if greetd has
	# none yet — once it exists it is the admin's. Nothing is enabled here:
	# `systemctl enable greetd` takes the VT from getty and needs a re-login,
	# which is scripts/session.sh's business, never an installer's. That script
	# asks about both — the config and the enable — right after this one runs.
	install -m755 "$root/phylax/data/greetd/phylax-greeter" "$bindir/phylax-greeter"
	ok "bin/phylax-greeter"
	# greetd's unit: a restart budget that outlasts a slow GPU probe, and no
	# ordering guess. It assumes the machine's KMS driver is in the initramfs —
	# see the drop-in's comment, which is the other half of that change.
	# A systemd drop-in, so it goes in only where systemd is running — on a runit
	# or OpenRC machine it is an inert file in a directory nothing reads. A staged
	# install (DESTDIR) always gets it: the machine being packaged FOR is not this
	# one, and leaving it out would ship an incomplete package.
	greetd_dropin="$destdir/etc/systemd/system/greetd.service.d"
	if [ -n "$destdir" ] || { have_systemd && [ -w /etc/systemd/system ]; }; then
		install -d "$greetd_dropin"
		src="$root/phylax/data/systemd/greetd-kallos.conf"
		[ -n "$destdir" ] || ! differs "$src" "$greetd_dropin/kallos.conf" ||
			later "systemd has not seen the new greetd drop-in" "sudo systemctl daemon-reload"
		install -m644 "$src" "$greetd_dropin/kallos.conf"
		ok "/etc/systemd/system/greetd.service.d/kallos.conf"
	elif ! have_systemd; then
		skip "greetd systemd drop-in — this machine runs $(init_system)"
		note "it only sets greetd's restart budget and its ordering after seatd"
	fi
fi
if want kosmos; then
	# udev: gamepads go to kosmos alone, and apps read the twin it makes of each
	# (the rule's comment says how). kosmos reads pads either way; without the
	# rule a game reads the real pad and hears what was meant for the overview.
	# The rule names kallos-act, which tells it a gamepad's hidraw node from
	# the rest: without the helper there it hides no hidraw node.
	udevdir="$destdir/etc/udev/rules.d"
	if [ -n "$destdir" ] || [ -w /etc/udev/rules.d ]; then
		install -d "$udevdir"
		rule=$(mktemp)
		sed "s|@BINDIR@|$prefix/bin|" "$root/kosmos/data/udev/72-kallos-gamepad.rules" >"$rule"
		[ -n "$destdir" ] || ! differs "$rule" "$udevdir/72-kallos-gamepad.rules" ||
			later "udev has not read the gamepad rule (applies to a pad plugged in after; restart the session first)" "sudo udevadm control --reload"
		install -m644 "$rule" "$udevdir/72-kallos-gamepad.rules"
		rm -f "$rule"
		ok "/etc/udev/rules.d/72-kallos-gamepad.rules"
	else
		warn "/etc/udev/rules.d/72-kallos-gamepad.rules not installed (no write access) — games read the real gamepad, past the overview"
		note "sed 's|@BINDIR@|$prefix/bin|' $root/kosmos/data/udev/72-kallos-gamepad.rules | sudo tee /etc/udev/rules.d/72-kallos-gamepad.rules"
	fi
	# seatd: its unit confines it to the device classes it names, and hidraw is
	# not one — kosmos reaches a gamepad's motors there (the drop-in's comment).
	# Only where seatd runs under systemd; logind hands out hidraw nodes itself.
	seatd_dropin="$destdir/etc/systemd/system/seatd.service.d"
	if [ -n "$destdir" ] || { have_systemd && [ -w /etc/systemd/system ] && [ -e /usr/lib/systemd/system/seatd.service ]; }; then
		install -d "$seatd_dropin"
		src="$root/kosmos/data/systemd/seatd-kallos.conf"
		# A reload re-applies a running unit's device rules: no restart, which
		# would end the session seatd is holding the seat for.
		[ -n "$destdir" ] || ! differs "$src" "$seatd_dropin/kallos.conf" ||
			later "systemd has not seen the new seatd drop-in (then replug the gamepad)" "sudo systemctl daemon-reload"
		install -m644 "$src" "$seatd_dropin/kallos.conf"
		ok "/etc/systemd/system/seatd.service.d/kallos.conf"
	elif ! have_systemd || [ ! -e /usr/lib/systemd/system/seatd.service ]; then
		skip "seatd drop-in — seatd is not a systemd service here"
	else
		warn "/etc/systemd/system/seatd.service.d/kallos.conf not installed (no write access) — no rumble on pads that take it over hidraw"
		note "sudo install -Dm644 $root/kosmos/data/systemd/seatd-kallos.conf /etc/systemd/system/seatd.service.d/kallos.conf"
	fi
fi
if want kallosd; then
	# udev: let the seat's user safely remove an external GPU (Settings > Displays >
	# Disconnect writes the card's sysfs `remove`). See the rule's comment. udev
	# reads /etc/udev/rules.d whichever init runs it, so there's no systemd test.
	udevdir="$destdir/etc/udev/rules.d"
	if [ -n "$destdir" ] || [ -w /etc/udev/rules.d ]; then
		install -d "$udevdir"
		src="$root/kallosd/data/udev/70-kallos-egpu.rules"
		[ -n "$destdir" ] || ! differs "$src" "$udevdir/70-kallos-egpu.rules" ||
			later "udev has not read the eGPU rule (applies to a card plugged in after)" "sudo udevadm control --reload"
		install -m644 "$src" "$udevdir/70-kallos-egpu.rules"
		ok "/etc/udev/rules.d/70-kallos-egpu.rules"
	else
		warn "/etc/udev/rules.d/70-kallos-egpu.rules not installed (no write access) — eGPU Disconnect can't remove the card"
		note "sudo install -m644 $root/kallosd/data/udev/70-kallos-egpu.rules /etc/udev/rules.d/"
	fi
	# logind: end the session's processes with the session, so a compositor crash
	# does not leave survivors holding the logind session open and the next login
	# inheriting the dead session's user manager. See the drop-in's comment; the
	# other half of that fix is kallosd's session activation.
	# Same rule as the greetd drop-in above: it configures logind, so it goes in
	# where logind is what is running. A staged install always gets it.
	logind_dropin="$destdir/etc/systemd/logind.conf.d"
	if [ -n "$destdir" ] || { have_systemd && [ -w /etc/systemd ]; }; then
		install -d "$logind_dropin"
		src="$root/kallosd/data/systemd/logind-kallos.conf"
		[ -n "$destdir" ] || ! differs "$src" "$logind_dropin/kallos.conf" ||
			later "logind has not read the new drop-in" "sudo systemctl restart systemd-logind"
		install -m644 "$src" "$logind_dropin/kallos.conf"
		ok "/etc/systemd/logind.conf.d/kallos.conf"
	elif ! have_systemd; then
		skip "logind drop-in — this machine runs $(init_system)"
		note "it ends the session's processes with the session; find your init's equivalent"
	else
		warn "/etc/systemd/logind.conf.d/kallos.conf not installed (no write access)"
		note "sudo install -Dm644 $root/kallosd/data/systemd/logind-kallos.conf /etc/systemd/logind.conf.d/kallos.conf"
	fi
fi
if want phylax; then
	greetd_conf="$destdir/etc/greetd/config.toml"
	if [ -e "$greetd_conf" ]; then
		# Arch's greetd package ships one (agreety, the text greeter), so on a
		# fresh install this is the line you will see. Overwriting it is a
		# question, not an install step — scripts/session.sh is where it gets
		# asked, and it backs the existing file up before answering yes.
		skip "/etc/greetd/config.toml exists — left alone (it is the admin's file)"
		if ! cmp -s "$root/phylax/data/greetd/config.toml" "$greetd_conf"; then
			note "it is not phylax's; './dev install' offers to replace it"
		fi
	elif [ -d "$destdir/etc/greetd" ] && [ -w "$destdir/etc/greetd" ] || [ -n "$destdir" ]; then
		install -d "$destdir/etc/greetd"
		install -m644 "$root/phylax/data/greetd/config.toml" "$greetd_conf"
		ok "/etc/greetd/config.toml"
	else
		warn "/etc/greetd/config.toml not installed (greetd absent, or no write access)"
	fi
fi

if [ "${#pending[@]}" -gt 0 ]; then
	if [ -n "${KALLOS_PENDING:-}" ]; then
		printf '%s\n' "${pending[@]}" >> "$KALLOS_PENDING"
	else
		sec "to apply"
		for p in "${pending[@]}"; do todo "${p%%	*}"; note "run: ${p#*	}"; done
	fi
fi

act "done — ensure $prefix/bin is on PATH"
