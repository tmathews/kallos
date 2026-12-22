#!/usr/bin/env bash
# Build the whole Kallos suite from the top of the tree.
#
# The suite is six Rust binaries:
#
#   kallosd    the system daemon and session root
#   kallosctl  the control CLI
#   hajime     the overlay
#   phylax     the locker and greeter
#   yggdrasil  the file browser, and the viewer for pictures, video and comics
#   kosmos     the compositor (./kosmos, its own cargo workspace)
#
# kosmos is built by delegating to kosmos/scripts/build.sh, which owns the
# Smithay checkout + patches and the build of its test clients — there is no
# second copy of that knowledge here. KWM_SRC relocates it.
#
# Everything is built UNPRIVILEGED, before scripts/install.sh runs under the
# sudo a system prefix needs: cargo under sudo would leave root-owned artifacts
# in each crate's target/ and break the next unprivileged build. install.sh
# only copies.
#
# Usage: scripts/build.sh [debug|release]   (default: debug)
#   KWM_SRC=<path>   where the compositor tree lives (default: ./kosmos)
#   KWM=0            skip the compositor (Rust-only build)
#   APPS=1           also build torrential, techne, dromos and pinax, and
#                    sentinel when its tree is here
#   TEST_CLIENTS=1   also build kosmos's test clients (scripts/rig.sh verify
#                    runs three of them; never installed)
#   ONLY="a b"       build just these (any of the binaries above, kosmos and
#                    the apps included) instead of the set APPS picks —
#                    ./dev install <name>... is what sets it
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
. "$root/scripts/lib/out.sh"

BT="${1:-debug}"
case "$BT" in
	release) CFG=release ;;
	debug) CFG=debug ;;
	*) err "usage: scripts/build.sh [debug|release]"; exit 2 ;;
esac

# The Rust crates, in dependency order. kallos-lib is not listed: it is a path
# dependency of all of them and cargo builds it as needed.
crates=(kallosd kallosctl hajime phylax yggdrasil)

# The apps are opt-in, so the session-suite iteration loop — which is what
# test.sh and everyday work run — stays as short as it is. They are ordinary
# cargo binaries with their assets baked in via include_bytes!, so appending
# them here is all it takes; install.sh appends the same four.
[ "${APPS:-0}" = 1 ] && crates+=(torrential techne dromos pinax) || true

# sentinel, the assistant, is an app too. It became a submodule after the
# others, so a checkout from before then may not have it: it is built when its
# tree is here and skipped, saying how to get it, when it is not. install.sh
# makes the same check.
if [ "${APPS:-0}" = 1 ]; then
	if [ -f "$root/sentinel/Cargo.toml" ]; then
		crates+=(sentinel)
	else
		sentinel_absent=1
	fi
fi

# A named subset replaces the set above outright. kosmos is not a crate here —
# it is its own workspace below — so naming it is what turns that half on.
if [ -n "${ONLY:-}" ]; then
	crates=()
	sentinel_absent=0
	want_kosmos=0
	for c in $ONLY; do
		[ "$c" = kosmos ] && want_kosmos=1 || crates+=("$c")
	done
	[ "$want_kosmos" = 1 ] || KWM=0
fi

if [ -n "${ONLY:-}" ]; then
	hdr "build — $CFG: $ONLY"
else
	hdr "build — $CFG$([ "${APPS:-0}" = 1 ] && echo ', with apps')$([ "${TEST_CLIENTS:-0}" = 1 ] && echo ', with test clients')"
fi

[ "${sentinel_absent:-0}" = 1 ] && skip "sentinel (not checked out: git submodule update --init sentinel)"

# ---- kosmos (its own workspace, plus the test clients) ----------------------
KWM_SRC="${KWM_SRC:-$root/kosmos}"
if [ "${KWM:-1}" = 0 ]; then
	skip "kosmos ($([ -n "${ONLY:-}" ] && echo "not named" || echo KWM=0))"
elif [ ! -x "$KWM_SRC/scripts/build.sh" ]; then
	die "no compositor tree at $KWM_SRC — set KWM_SRC=<path>, or KWM=0 to skip"
else
	act "building kosmos ($CFG) in $KWM_SRC"
	TEST_CLIENTS="${TEST_CLIENTS:-0}" "$KWM_SRC/scripts/build.sh" "$BT"
fi

# ---- the Rust suite -------------------------------------------------------
# cargo's profile directory names happen to match our config names.
command -v cargo >/dev/null || die "cargo not found"
for c in "${crates[@]+"${crates[@]}"}"; do
	[ -f "$root/$c/Cargo.toml" ] || die "missing $root/$c/Cargo.toml"
	act "building $c ($CFG)"
	( cd "$root/$c" && cargo build $([ "$CFG" = release ] && echo --release) )
done

sec "built"
[ "${KWM:-1}" = 0 ] || ok "$KWM_SRC/target/$CFG/kosmos"
for c in "${crates[@]+"${crates[@]}"}"; do ok "$root/$c/target/$CFG/$c"; done
