#!/usr/bin/env bash
# Keeps a home the way its owner arranges it: no Desktop, Documents, Music and
# so on appearing at login because a tool thinks every home has them.
#
# The tool is xdg-user-dirs. It is not one of Kallos's packages, but others
# pull it in, and its updater runs at every login. In a home it has not seen it
# creates the whole set of folders. Kallos never creates one: the folders
# programs use are picked in Settings > Storage > Locations, or there are none.
#
# `./dev install` offers this. It writes to the user's own config directory
# only, so it needs no root, and it can run before xdg-user-dirs is installed.
#
# What it writes, and why it takes both:
#
#   user-dirs.conf   `enabled=False`, the updater's own off switch. The file
#                    below is not enough by itself: a kind of folder it does
#                    not list, such as one a later version adds, would still
#                    be created. The updater also forgets a chosen folder that
#                    is missing at login, such as one on an unplugged drive.
#   user-dirs.dirs   every kind of folder set to the home directory, which is
#                    how the file says "none". Programs read this one, and with
#                    no answer some create a default folder of their own.
#
# Two things it deliberately does NOT do:
#
#   * touch either file when it exists. It holds somebody's choices.
#   * remove folders. Which of them are wanted is not for a script to say.
#
# Usage: scripts/home.sh [check|apply|revert]   (default: check)
#   YES=1     don't prompt
set -euo pipefail
cd "$(dirname "$0")/.."
. "$PWD/scripts/lib/out.sh"

mode="${1:-check}"
case "$mode" in
	check|apply|revert) ;;
	*) err "usage: scripts/home.sh [check|apply|revert]"; exit 2 ;;
esac

# A relative XDG_CONFIG_HOME is invalid and ignored, as everywhere in Kallos.
case "${XDG_CONFIG_HOME:-}" in
	/*) config="$XDG_CONFIG_HOME" ;;
	*)  config="$HOME/.config" ;;
esac
conf="$config/user-dirs.conf"
dirs="$config/user-dirs.dirs"
mark="# Written by kallos: scripts/home.sh"
# Every kind xdg-user-dirs has, as in kallos-lib's user_dirs.
KINDS=(DESKTOP DOWNLOAD TEMPLATES PUBLICSHARE DOCUMENTS MUSIC PICTURES VIDEOS PROJECTS)

conf_body() {
	echo "$mark"
	echo "# No folders are created at login."
	echo "enabled=False"
}
dirs_body() {
	echo "$mark"
	echo "# \$HOME/ means none. Settings > Storage > Locations sets these."
	local k
	for k in "${KINDS[@]}"; do echo "XDG_${k}_DIR=\"\$HOME/\""; done
}

# A dangling link counts: it is somebody's setup, not a missing file.
there() { [ -e "$1" ] || [ -L "$1" ]; }
ours() { [ -f "$1" ] && head -1 "$1" | grep -qxF "$mark"; }

hdr "home folders"

# ---- revert ---------------------------------------------------------------
# Only what is still exactly as written here: once a folder has been picked,
# the file is the user's.
if [ "$mode" = revert ]; then
	n=0
	for f in conf dirs; do
		path="${!f}"
		if ! ours "$path"; then
			there "$path" && skip "$path was not written here — left alone"
		elif [ "$(cat "$path")" = "$("${f}_body")" ]; then
			rm "$path"
			act "removed $path"
			n=$((n + 1))
		else
			skip "$path has been changed since — left alone"
		fi
	done
	[ "$n" -gt 0 ] || say "nothing to revert"
	exit 0
fi

# ---- check ----------------------------------------------------------------
todo=0
if ! there "$conf"; then
	todo "folders may be created in this home at login"
	note "$conf would turn that off"
	todo=1
elif grep -qiE '^[[:space:]]*enabled[[:space:]]*=[[:space:]]*false[[:space:]]*$' "$conf" 2>/dev/null; then
	ok "no folders are created at login"
else
	skip "$conf is yours and leaves the updater on — left alone"
fi
if ! there "$dirs"; then
	todo "programs are not told which folders to use, so some create their own"
	note "$dirs would say none"
	todo=1
else
	ok "programs are told which folders to use"
fi

[ "$todo" = 1 ] || exit 0
if [ "$mode" = check ]; then
	note "run: scripts/home.sh apply"
	exit 0
fi

# ---- apply ----------------------------------------------------------------
if [ -z "${YES:-}" ]; then
	echo
	say "This writes the missing files to $config."
	say "Folders already in this home stay. scripts/home.sh revert undoes it."
	read -r -p "   Apply? [y/N] " a
	case "$a" in y|Y|yes|YES) ;; *) act "aborted"; exit 1 ;; esac
fi

echo
mkdir -p "$config"
for f in conf dirs; do
	path="${!f}"
	there "$path" && continue
	"${f}_body" > "$path"
	act "wrote $path"
done
