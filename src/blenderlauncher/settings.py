import contextlib
import json
import os
import pathlib
import shlex
import sys
import tempfile

try:
    import fcntl
except ImportError:  # not POSIX: writes stay atomic, just not serialized
    fcntl = None


def _contract_home(path):
    """Show paths under the home directory as `~/...`, as the settings file stores them."""
    path = pathlib.Path(path)
    try:
        return str(pathlib.Path("~") / path.relative_to(pathlib.Path.home()))
    except ValueError:
        return str(path)


def _host_config_home():
    """The host config directory, even when the app runs inside the Flatpak."""
    if "FLATPAK_ID" in os.environ:
        return pathlib.Path.home() / ".config"
    return pathlib.Path(os.environ.get("XDG_CONFIG_HOME") or pathlib.Path.home() / ".config")


def _user_dirs_download_dir():
    """Read XDG_DOWNLOAD_DIR from user-dirs.dirs when it is available."""
    user_dirs = _host_config_home() / "user-dirs.dirs"
    try:
        lines = user_dirs.read_text().splitlines()
    except OSError:
        return None
    for line in lines:
        if line.startswith("XDG_DOWNLOAD_DIR="):
            try:
                values = shlex.split(line.split("=", 1)[1])
            except ValueError:
                return None
            return os.path.expandvars(values[0]) if values else None
    return None


def default_download_dir():
    """The user's XDG Downloads directory (localized, from user-dirs.dirs)."""
    path = _user_dirs_download_dir()
    if path is None and "FLATPAK_ID" not in os.environ:
        try:
            from gi.repository import GLib

            path = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD)
        except (ImportError, ValueError):
            path = None
    return _contract_home(path or pathlib.Path.home() / "Downloads")


def config_dir():
    """Directory holding settings.json, named after this package.

    Normally `$XDG_CONFIG_HOME/blenderlauncher`. Inside the Flatpak,
    XDG_CONFIG_HOME is a private per-app directory, so we use the host's
    `~/.config/blenderlauncher` instead — the path the manifest's
    `--filesystem=xdg-config/blenderlauncher` permission exposes — so the GUI and
    the host CLI keep sharing one settings file.
    """
    return _host_config_home() / __package__


DEFAULTS = {
    "download_dir": default_download_dir(),
    "auto_cleanup": False,
    "keep_versions": 3,
    "branch_filter": "all",
    # None: auto-detect from the platform we are running on (core.detect_os)
    "filter_os": None,
    # extract directory of the build last launched or fetched; documents opened
    # with "Open with most recently used build" go to it
    "last_build": None,
}

CONFIG_DIR = config_dir()
CONFIG_FILE = CONFIG_DIR / "settings.json"


def load():
    """Load settings from disk, falling back to defaults.

    Every key in `DEFAULTS` is present in the result, so callers index it
    directly rather than repeating defaults with `.get()`.
    """
    settings = dict(DEFAULTS)
    if CONFIG_FILE.exists():
        try:
            with open(CONFIG_FILE) as f:
                settings.update(json.load(f))
        except (json.JSONDecodeError, OSError):
            pass
    return settings


@contextlib.contextmanager
def _locked():
    """Hold an exclusive lock that serializes settings writers.

    The GUI and the CLI (or two GUI instances) can write at the same time; the
    lock keeps a read-modify-write such as `record_last_build()` from
    interleaving with another write."""
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    if fcntl is None:
        yield
        return
    with open(CONFIG_DIR / ".settings.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def _write(settings):
    """Replace the settings file atomically, so no reader ever sees it half written."""
    fd, tmp = tempfile.mkstemp(dir=CONFIG_DIR, prefix=".settings-", suffix=".json")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(settings, f, indent=2)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, CONFIG_FILE)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


# Keys only `record_last_build()` writes. A front-end saving its preferences
# keeps whatever is on disk for them instead of its own possibly stale copy:
# the CLI may have recorded a newer build since the GUI loaded its settings.
_RECORDED_KEYS = ("last_build",)


def _read_stored():
    """The settings file's contents as stored (no defaults), {} if missing or unreadable."""
    try:
        with open(CONFIG_FILE) as f:
            stored = json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return {}  # writes are atomic, so unreadable means corrupt, not mid-write
    return stored if isinstance(stored, dict) else {}


def save(settings):
    """Save settings to disk.

    Keys that `record_last_build()` maintains keep their stored values, which
    are also copied back into `settings` so the caller stays current."""
    with _locked():
        stored = _read_stored()
        for key in _RECORDED_KEYS:
            if key in stored:
                settings[key] = stored[key]
        _write(settings)


def record_last_build(settings, extract_path):
    """Remember `extract_path` as the most recently used build.

    Updates `settings` in place, so a front-end holding the loaded dict stays in
    sync, but writes only this key to disk: launching a build should not freeze
    the other defaults into the file or save options given on the command line.

    Best effort: a write failure is reported on stderr and returns False rather
    than getting in the way of the launch it records."""
    value = _contract_home(extract_path)
    settings["last_build"] = value
    try:
        with _locked():
            stored = _read_stored()
            stored["last_build"] = value
            _write(stored)
    except OSError as e:
        print(f"Warning: could not record the last used build in {CONFIG_FILE}: {e}", file=sys.stderr)
        return False
    return True
