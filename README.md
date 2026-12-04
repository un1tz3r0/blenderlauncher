# Blender Launcher

A modern GTK4 and Libadwaita application for downloading, extracting, and launching Blender daily builds.

<p align="center"><img src="icons/blenderlauncher_large.svg" alt="Blender Launcher icon" width="160"></p>

![The main window, listing downloaded alpha builds ready to launch](doc/main.png)

## Features

- **Daily Build Scraping:** Automatically fetches the latest daily builds from `builder.blender.org`.
- **Release Date Tracking:** Displays release dates and sorts versions chronologically so the latest is always at the top.
- **Branch Filter:** Narrow the list to a single branch (stable, beta, alpha, ...); branches are discovered from the builds page and color-coded in the list.
- **Download Management:** Supports downloading archives with progress bars and ETA estimation.
- **Automatic Extraction:** Handles `.tar.xz` archives and extracts them to a configurable directory.
- **Smart Cleanup:** Automatically cleans up old versions based on a user-defined keep count.
- **Native Experience:** Built with GTK4 and Libadwaita for a consistent GNOME look and feel.
- **Persistent Metadata:** Stores release dates in `.date` files to ensure sorting remains correct even after restarts or local changes.

## Installation

### Prerequisites

Ensure you have the following system dependencies installed:

- Python 3.11+
- GTK4
- Libadwaita
- `tar` (for extraction)
- GObject Introspection development files, needed to build PyGObject during `uv sync`
  (`libgirepository-2.0-dev` on Debian/Ubuntu, `gobject-introspection-devel` on Fedora)

### Running, from source, with `uv` (Recommended)

This will run **blenderlauncher** without installing anything, right from the cloned source tree (this repo).

First, clone the repo and `cd` to it:

```bash
git clone https://github.com/un1tz3r0/blenderlauncher
cd blenderlauncher
```

Then make sure your virtual environment is setup and launch the program:

```bash
uv sync
uv run blenderlauncher-gui
```

### One-step install from source

`install-ubuntu.sh` installs any missing distro packages (with `sudo` when not
root), builds the package into a private virtualenv, and installs the
`blenderlauncher-gui` / `blenderlauncher-cli` commands, desktop entries, icons and
`.blend` file associations. Despite the name it handles Debian/Ubuntu (apt),
Fedora (dnf) and Arch (pacman) and their derivatives. It installs to `~/.local`,
or to `/usr/local` when run as root (override with `PREFIX=...`). Desktop
entries, icons and MIME data go where the desktop looks for them —
`$XDG_DATA_HOME` (normally `~/.local/share`), or `/usr/local/share` as root —
whatever the prefix (override with `DATADIR=...`). For a user install it also
makes Blender Launcher the default app for `.blend` files. A failed update keeps
the previously installed version working.

```bash
./install-ubuntu.sh               # from a checkout: install or update
./install-ubuntu.sh --uninstall   # remove what it installed
```

Without a checkout, it fetches the sources itself:

```bash
curl -fsSL https://raw.githubusercontent.com/un1tz3r0/blenderlauncher/main/install-ubuntu.sh | bash
```

### Installing on desktop linux distros

Use `scripts/install-desktop.sh`, it will install the python sources, icons and a `.desktop` file so that the program appears in your desktop environment's applications menu.

```bash
bash scripts/install-desktop.sh
```

### Manual Installation

```bash
pip install .
```

### Flatpak

You can build a flatpak package that can be installed with `flatpak install` using the `scripts/build-flatpak.sh` script. It needs `flatpak-builder` and `uv`; the GNOME runtime and SDK named in the manifest are installed automatically, and the Python dependencies are the exact versions pinned in `uv.lock`.

```bash
bash scripts/build-flatpak.sh
```

### CI and Releases

GitHub Actions runs the tests and builds a Python wheel and Flatpak bundle for pushes and pull requests. To publish a GitHub release with both installable packages attached, push a version tag matching `pyproject.toml` (for example, `v0.2.1`).

## Usage

### GUI

Launch the graphical interface to manage your Blender builds:

```bash
blenderlauncher-gui
```

### Opening .blend files

Installing the desktop entry (`scripts/install-desktop.sh` or the Flatpak)
registers Blender Launcher for `.blend` files and their `.blend1`, `.blend2`, …
backups. Your file manager's *Open With* menu then offers two choices:

- **Blender Launcher** shows the window with the file in the banner
  ("Choose a version to open *file.blend* with…"). Every build's button becomes
  *Open*, *Extract & Open* or *Download & Open*, and the chosen build starts
  with that file instead of the default scene. The × next to the file name
  leaves this mode.
- **Most Recently Used Blender Build** opens the file straight away with the
  build you last launched or downloaded, without showing the window. If no
  build is on disk yet, it falls back to the window so you can pick one.

The same is available from a terminal:

```bash
blenderlauncher-gui scene.blend                # choose a build in the window
blenderlauncher-gui --open-recent scene.blend  # most recently used build
blenderlauncher-cli scene.blend                # newest build, downloading if needed
blenderlauncher-cli --recent scene.blend       # most recently used build, offline
```

### CLI

A command-line front-end is also available for quick updates and launches. It
shares the scraping, download, extraction and cleanup code — and the settings
file — with the GUI:

```bash
blenderlauncher-cli              # download (if needed) and launch the newest build
blenderlauncher-cli --show       # numbered list of remote + local builds
blenderlauncher-cli --last 1     # skip the newest build, e.g. when it is broken
blenderlauncher-cli --no-run     # just print the path of the blender executable
blenderlauncher-cli --cleanup --keep 3
blenderlauncher-cli --recent     # run the most recently used build, no network
blenderlauncher-cli scene.blend  # open a file with the build that gets launched
```

The platform whose builds are considered is detected from the system you are
running on; override it with `--os linux|macos|windows` (extraction and launch
currently only support the Linux `.tar.xz` builds) or by setting `filter_os` in
`$XDG_CONFIG_HOME/blenderlauncher/settings.json` (normally
`~/.config/blenderlauncher/settings.json`). Run `blenderlauncher-cli --help` for
the full list of options.

From a source checkout without installing, use
`uv run python -m blenderlauncher.cli` (or `PYTHONPATH=src python3 -m blenderlauncher.cli`).

## Configuration

Preferences can be adjusted within the GUI, including:
- Download directory
- Auto-cleanup toggle
- Number of versions to keep

![The Preferences window: download directory, auto-cleanup toggle and number of versions to keep](doc/prefs.png)

The branch selection and platform override are stored alongside these in
`$XDG_CONFIG_HOME/blenderlauncher/settings.json` (normally
`~/.config/blenderlauncher/settings.json`). The Flatpak reads and writes the
same `~/.config` file, so it shares settings with a host install of the CLI.
The download directory defaults to your desktop's Downloads folder.

## License

This project is licensed under the terms of the MIT license (or whichever license is specified in the project).
