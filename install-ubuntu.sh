#!/usr/bin/env bash
# One-step install of Blender Launcher from source: fetch the sources (unless run
# from a checkout), install missing distro packages, build the Python package into
# a private virtualenv, and install commands, desktop entries, icons and MIME data.
#   ./install-ubuntu.sh               install or update
#   ./install-ubuntu.sh --uninstall   remove everything this script installed
#   curl -fsSL https://raw.githubusercontent.com/un1tz3r0/blenderlauncher/main/install-ubuntu.sh | bash
# Despite the name it also handles Fedora and Arch (and their derivatives).
# Environment: PREFIX for the commands and the virtualenv (default ~/.local, or
#                /usr/local when run as root),
#              DATADIR for desktop entries, icons and MIME data (default
#                $XDG_DATA_HOME or ~/.local/share, or /usr/local/share as root),
#              REPO and BRANCH (where to fetch the sources from when not in a checkout)
set -euo pipefail

# --- helpers for the distro package manager ---

# Distro-aware package checks/installs for apt (Debian/Ubuntu), dnf (Fedora/RHEL) and pacman (Arch).
#
#   ensure_pkgs zenity unzip \
#     debian: 'libjack0>=1.9' \
#     fedora: jack-audio-connection-kit \
#     arch:   jack2
#
# Specs before any section, or under "all:", apply everywhere. A section "a,b:" applies when
# a or b is this system's ID or one of its ID_LIKE entries from /etc/os-release, so "debian:"
# also covers Ubuntu and Mint, and "arch:" covers Manjaro and EndeavourOS.

_os_ids=($( . /etc/os-release 2>/dev/null; echo "${ID-} ${ID_LIKE-}" ))

_have() { command -v "$1" >/dev/null; }
_root() { if ((EUID)); then sudo "$@"; else "$@"; fi; }

if _have dpkg-query && _have apt-get; then
  _pkg_vers()    { dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null | sed -n 's/^installed //p'; }
  _pkg_ge()      { dpkg --compare-versions "$1" ge "$2"; }
  _pkg_install() { _root apt-get update -qq && _root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"; }
elif _have rpm && _have dnf; then
  _pkg_vers()    { rpm -q --quiet "$1" && rpm -q --qf '%|EPOCH?{%{EPOCH}:}:{}|%{VERSION}-%{RELEASE}\n' "$1"; }
  _pkg_ge()      { (( $(rpm --eval "%{lua:print(rpm.vercmp('$1', '$2'))}") >= 0 )); }
  _pkg_install() { _root dnf install -y -q "$@"; }
elif _have pacman; then
  _pkg_vers()    { pacman -Q "$1" 2>/dev/null | cut -d' ' -f2; }
  _pkg_ge()      { (( $(vercmp "$1" "$2") >= 0 )); }
  _pkg_install() { _root pacman -S --needed --noconfirm "$@"; }
else
  _pkg_vers()    { return 1; }
  _pkg_install() { echo "no supported package manager (apt, dnf, pacman)" >&2; return 1; }
fi

# has_pkg NAME [MINVER]: true if NAME is installed and, if MINVER is given, its version is >= MINVER
has_pkg() {
  local v
  while read -r v; do
    [[ -z ${2-} ]] || _pkg_ge "$v" "$2" && return 0
  done < <(_pkg_vers "$1")
  return 1
}

# pkg_ok SPEC: has_pkg for a "name" or "name>=minver" spec
pkg_ok() { if [[ $1 == *'>='* ]]; then has_pkg "${1%%>=*}" "${1#*>=}"; else has_pkg "$1"; fi; }

# ensure_pkgs [SECTION:] SPEC...: install whatever this distro's specs are missing; fail listing what's still unsatisfied
ensure_pkgs() {
  local s id on=1 specs=() missing=() failed=()
  for s; do
    if [[ $s == *: ]]; then
      on=
      for id in all "${_os_ids[@]}"; do [[ ,${s%:}, == *,$id,* ]] && on=1; done
    elif [[ $on ]]; then
      specs+=("$s")
    fi
  done
  for s in "${specs[@]}"; do pkg_ok "$s" || missing+=("${s%%>=*}"); done
  ((${#missing[@]})) || return 0
  _pkg_install "${missing[@]}" || true
  for s in "${specs[@]}"; do pkg_ok "$s" || failed+=("$s"); done
  ((${#failed[@]})) || return 0
  echo "unsatisfied: ${failed[*]}" >&2
  return 1
}

# --- locations ---

REPO=${REPO:-https://github.com/un1tz3r0/blenderlauncher.git}
BRANCH=${BRANCH:-main}
if ((EUID)); then PREFIX=${PREFIX:-$HOME/.local}; else PREFIX=${PREFIX:-/usr/local}; fi
LIBDIR=$PREFIX/lib/blenderlauncher   # the virtualenv and the record of installed data
VENV=$LIBDIR/venv
MANIFEST=$LIBDIR/installed-files     # data files under $SHARE, relative to it
DATADIR_RECORD=$LIBDIR/datadir       # where they went, for --uninstall
# Data goes where the desktop looks for it, whatever PREFIX is: a custom PREFIX
# or XDG_DATA_HOME would otherwise leave the entries and icons undiscoverable.
if [[ ${1:-} == --uninstall && -f $DATADIR_RECORD ]]; then
  SHARE=$(<"$DATADIR_RECORD")
elif ((EUID)); then
  SHARE=${DATADIR:-${XDG_DATA_HOME:-$HOME/.local/share}}
else
  SHARE=${DATADIR:-/usr/local/share}
fi
COMMANDS=(blenderlauncher-gui blenderlauncher-cli)
MIME=application/x-blender

have() { command -v "$1" >/dev/null; }

# desktop_exec_arg PATH: PATH quoted as one argument of a desktop entry's Exec key:
# reserved characters escaped inside double quotes, % doubled, then backslashes
# escaped again because the key's value is itself an escaped string
desktop_exec_arg() {
  local s=$1 bs='\'
  s=${s//"$bs"/"$bs$bs"}
  s=${s//'"'/"$bs\""}
  s=${s//'`'/"$bs\`"}
  s=${s//'$'/"$bs\$"}
  s="\"${s//%/%%}\""
  printf '%s' "${s//"$bs"/"$bs$bs"}"
}

# in_data_search_path DIR: true if desktops look for data in DIR
in_data_search_path() {
  local d
  IFS=: read -ra dirs <<<"${XDG_DATA_HOME:-$HOME/.local/share}:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
  for d in "${dirs[@]}"; do [[ ${d%/} == "${1%/}" ]] && return 0; done
  return 1
}

# On exit: drop temp dirs, and settle an update's virtualenv swap: keep the new
# one on success, put the previous one back on failure so the installed
# commands and desktop entries keep working.
cleanup() {
  local status=$?
  [[ -n ${TMP-} ]] && rm -rf "$TMP"
  [[ -n ${STAGE-} ]] && rm -rf "$STAGE"
  if [[ -d $VENV.previous ]]; then
    if ((status)); then
      rm -rf "$VENV" && mv "$VENV.previous" "$VENV"
      echo "install failed; the previously installed version is still in place" >&2
    else
      rm -rf "$VENV.previous"
    fi
  fi
}
trap cleanup EXIT

refresh_caches() {
  have update-mime-database && [[ -d $SHARE/mime/packages ]] && update-mime-database "$SHARE/mime"
  have update-desktop-database && update-desktop-database -q "$SHARE/applications"
  have gtk-update-icon-cache && gtk-update-icon-cache -qtf "$SHARE/icons/hicolor" 2>/dev/null || true
}

if [[ ${1:-} == --uninstall ]]; then
  [[ -f $MANIFEST ]] || { echo "nothing installed under $PREFIX ($MANIFEST not found)" >&2; exit 1; }
  while read -r f; do rm -f "$SHARE/$f"; done <"$MANIFEST"
  for cmd in "${COMMANDS[@]}"; do
    [[ $(readlink "$PREFIX/bin/$cmd" 2>/dev/null) == "$VENV/bin/$cmd" ]] && rm -f "$PREFIX/bin/$cmd"
  done
  rm -rf "$LIBDIR"
  refresh_caches
  echo "Blender Launcher removed from $PREFIX"
  exit
fi

# --- packages ---

# tar and xz unpack the Blender builds; the GUI needs GTK 4 and libadwaita >= 1.4
# (SpinRow, SwitchRow); the desktop/mime tools refresh the caches after installing.
ensure_pkgs git tar desktop-file-utils shared-mime-info \
  debian: python3 python3-venv python3-gi gir1.2-gtk-4.0 'gir1.2-adw-1>=1.4' xz-utils \
  fedora: python3 python3-gobject gtk4 'libadwaita>=1.4' xz \
  arch: python python-gobject gtk4 'libadwaita>=1.4' xz

python3 - <<'EOF'
import sys
if sys.version_info < (3, 11):
    sys.exit(f"Python 3.11+ required, found {sys.version.split()[0]}")
try:
    import gi
    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gtk
except (ImportError, ValueError) as e:
    sys.exit(f"{e}\nInstall PyGObject with GTK 4 and libadwaita, for example:\n"
             "  Debian/Ubuntu: sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1\n"
             "  Fedora:        sudo dnf install python3-gobject gtk4 libadwaita\n"
             "  Arch:          sudo pacman -S python-gobject gtk4 libadwaita")
EOF

# --- sources: this checkout, or a fresh clone when run on its own (e.g. piped from curl) ---

SRC=
if [[ -n ${BASH_SOURCE[0]:-} && -f ${BASH_SOURCE[0]} ]]; then
  SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
  grep -qs '^name = "blenderlauncher"' "$SRC/pyproject.toml" || SRC=
fi
if [[ -z $SRC ]]; then
  TMP=$(mktemp -d)
  echo "Fetching $REPO ($BRANCH) ..."
  git clone -q --depth 1 --branch "$BRANCH" "$REPO" "$TMP/blenderlauncher"
  SRC=$TMP/blenderlauncher
fi
APP_ID=$(source "$SRC/scripts/common.sh" && echo "$APP_ID")

# --- build and install ---

# A private virtualenv keeps the pip dependencies away from the system Python.
# --system-site-packages lets it use the distro's PyGObject, which needs the
# system GTK and is not worth building with pip.
echo "Building into $VENV ..."
# an update builds a fresh virtualenv and keeps the working one aside until the
# whole install succeeds (see cleanup); a virtualenv cannot be moved once built
[[ -d $VENV.previous && ! -d $VENV ]] && mv "$VENV.previous" "$VENV"  # interrupted run
rm -rf "$VENV.previous"
[[ -d $VENV ]] && mv "$VENV" "$VENV.previous"
python3 -m venv --system-site-packages "$VENV"
# pyproject's dependencies, minus PyGObject (from the distro, see above)
mapfile -t DEPS < <("$VENV/bin/python" - "$SRC/pyproject.toml" <<'EOF'
import re, sys, tomllib
with open(sys.argv[1], "rb") as f:
    deps = tomllib.load(f)["project"]["dependencies"]
for dep in deps:
    if re.match(r"pygobject\b", dep, re.IGNORECASE) is None:
        print(dep)
EOF
)
"$VENV/bin/python" -m pip install --quiet --disable-pip-version-check "${DEPS[@]}"
"$VENV/bin/python" -m pip install --quiet --disable-pip-version-check --no-deps "$SRC"

mkdir -p "$PREFIX/bin"
for cmd in "${COMMANDS[@]}"; do ln -sfn "$VENV/bin/$cmd" "$PREFIX/bin/$cmd"; done

# desktop entries, metainfo, icons and MIME data, staged first so the files can
# be recorded for --uninstall
STAGE=$(mktemp -d)
"$SRC/scripts/install-data.sh" "$STAGE"
# The entries run the bare command, which a graphical session cannot find when
# $PREFIX/bin is not on its PATH (a custom prefix, or ~/.local/bin before its
# first login). Point them at the installed command, keeping arguments such as
# --open-recent %f.
GUI_EXEC=$(desktop_exec_arg "$PREFIX/bin/blenderlauncher-gui")
for desktop in "$STAGE"/applications/*.desktop; do
  while IFS= read -r line; do
    [[ $line == Exec=blenderlauncher-gui* ]] && line="Exec=$GUI_EXEC${line#Exec=blenderlauncher-gui}"
    printf '%s\n' "$line"
  done <"$desktop" >"$desktop.new"
  mv "$desktop.new" "$desktop"
done
(cd "$STAGE" && find . -type f -printf '%P\n') >"$MANIFEST"
printf '%s\n' "$SHARE" >"$DATADIR_RECORD"
mkdir -p "$SHARE"
cp -r "$STAGE/." "$SHARE/"
refresh_caches

# The default handler is per user, so only set it for a user install, and only
# when the desktop can actually find the entry it names.
if ! in_data_search_path "$SHARE"; then
  echo "warning: $SHARE is not in the desktop's data search path (XDG_DATA_HOME," \
    "XDG_DATA_DIRS), so the menu entry and .blend association will not be found;" \
    "not changing the default handler" >&2
elif ((EUID)) && have xdg-mime; then
  xdg-mime default "$APP_ID.desktop" "$MIME"
  echo "default handler for *.blend: $(xdg-mime query default "$MIME")"
fi

echo "Blender Launcher installed to $PREFIX (desktop data in $SHARE)"
[[ :$PATH: == *":$PREFIX/bin:"* ]] || echo "note: $PREFIX/bin is not on PATH" >&2
