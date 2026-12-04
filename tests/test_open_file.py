"""Opening .blend files: the build chosen for them and how Blender is started."""

import configparser
import json
import os
import pathlib
import stat

import pytest

from blenderlauncher import APP_ID, core, settings

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUILD = "blender-5.0.0-stable+v50.abc123-linux.x86_64-release"


def make_build(download_dir, name=BUILD, mtime=None):
    """A fake extracted build whose `blender` records its arguments."""
    archive = download_dir / f"{name}.tar.xz"
    archive.touch()
    if mtime is not None:
        os.utime(archive, (mtime, mtime))
    extract = download_dir / name
    extract.mkdir()
    blender = extract / "blender"
    blender.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > "{download_dir}/args"\n')
    blender.chmod(blender.stat().st_mode | stat.S_IXUSR)
    return extract


def test_launch_passes_absolute_blend_file(tmp_path, monkeypatch):
    extract = make_build(tmp_path)
    (tmp_path / "scene.blend1").touch()
    monkeypatch.chdir(tmp_path)
    assert core.launch_blender(extract, "scene.blend1").wait() == 0
    # absolute, and no "--": Blender would pass everything after it to Python
    assert (tmp_path / "args").read_text().splitlines() == [str(tmp_path / "scene.blend1")]


def test_launch_without_file_opens_startup_scene(tmp_path):
    extract = make_build(tmp_path)
    assert core.launch_blender(extract).wait() == 0
    assert (tmp_path / "args").read_text().split() == []


def test_recent_build_prefers_last_used(tmp_path):
    older = make_build(tmp_path, "blender-4.5.0-stable+v45.aaa-linux.x86_64-release", mtime=1_000)
    make_build(tmp_path, "blender-5.0.0-stable+v50.bbb-linux.x86_64-release", mtime=2_000)
    assert core.recent_build_dir(tmp_path, str(older), os_filter="linux") == older


def test_recent_build_falls_back_to_newest_extracted(tmp_path):
    make_build(tmp_path, "blender-4.5.0-stable+v45.aaa-linux.x86_64-release", mtime=1_000)
    newer = make_build(tmp_path, "blender-5.0.0-stable+v50.bbb-linux.x86_64-release", mtime=2_000)
    gone = tmp_path / "deleted-build"
    assert core.recent_build_dir(tmp_path, str(gone), os_filter="linux") == newer
    assert core.recent_build_dir(tmp_path, None, os_filter="linux") == newer


def test_recent_build_skips_incomplete_extraction(tmp_path):
    usable = make_build(tmp_path, "blender-4.5.0-stable+v45.aaa-linux.x86_64-release", mtime=1_000)
    broken = make_build(tmp_path, "blender-5.0.0-stable+v50.bbb-linux.x86_64-release", mtime=2_000)
    (broken / "blender").unlink()  # extraction interrupted before the executable
    assert core.recent_build_dir(tmp_path, None, os_filter="linux") == usable


def test_recent_build_none_without_extracted_builds(tmp_path):
    (tmp_path / f"{BUILD}.tar.xz").touch()  # downloaded only
    assert core.recent_build_dir(tmp_path, None, os_filter="linux") is None


def test_record_last_build_writes_only_that_key(tmp_path, monkeypatch):
    config_file = tmp_path / "settings.json"
    config_file.write_text(json.dumps({"keep_versions": 5}))
    monkeypatch.setattr(settings, "CONFIG_DIR", tmp_path)
    monkeypatch.setattr(settings, "CONFIG_FILE", config_file)
    loaded = settings.load()
    settings.record_last_build(loaded, tmp_path / "some-build")
    assert loaded["last_build"] == str(tmp_path / "some-build")
    assert json.loads(config_file.read_text()) == {
        "keep_versions": 5,
        "last_build": str(tmp_path / "some-build"),
    }


def desktop_entries():
    for path in sorted((ROOT / "data").glob(f"{APP_ID}*.desktop")):
        parser = configparser.ConfigParser(interpolation=None)
        parser.optionxform = str
        parser.read(path)
        yield path.name, parser["Desktop Entry"]


@pytest.mark.parametrize("name,entry", list(desktop_entries()), ids=lambda v: v if isinstance(v, str) else "")
def test_desktop_entries_open_blend_files(name, entry):
    assert "application/x-blender" in entry["MimeType"].split(";")
    assert entry["Exec"].split()[-1] == "%f"
    assert entry["Icon"] == APP_ID
    assert entry["StartupWMClass"] == APP_ID


def test_open_recent_entry_uses_the_gui_option():
    entries = dict(desktop_entries())
    recent = entries[f"{APP_ID}.OpenRecent.desktop"]
    assert "--open-recent" in recent["Exec"].split()
    assert recent["NoDisplay"] == "true"
    assert "--open-recent" not in entries[f"{APP_ID}.desktop"]["Exec"]


def test_mime_package_covers_backups():
    import fnmatch
    import xml.etree.ElementTree as ET

    ns = {"m": "http://www.freedesktop.org/standards/shared-mime-info"}
    root = ET.parse(ROOT / "data" / f"{APP_ID}.xml").getroot()
    globs = [g.get("pattern") for g in root.findall("m:mime-type[@type='application/x-blender']/m:glob", ns)]
    for name in ["a.blend1", "a.blend2", "a.blend10", "a.blend32"]:
        assert any(fnmatch.fnmatch(name, g) for g in globs), name
    assert not any(fnmatch.fnmatch("a.blend", g) for g in globs)  # already in shared-mime-info


def test_record_last_build_failure_does_not_raise(tmp_path, monkeypatch, capsys):
    config_dir = tmp_path / "not-a-dir"
    config_dir.write_text("")  # a file where the config directory should be
    monkeypatch.setattr(settings, "CONFIG_DIR", config_dir)
    monkeypatch.setattr(settings, "CONFIG_FILE", config_dir / "settings.json")
    loaded = dict(settings.DEFAULTS)
    assert settings.record_last_build(loaded, tmp_path / "some-build") is False
    assert loaded["last_build"] == str(tmp_path / "some-build")
    assert "could not record" in capsys.readouterr().err


def test_concurrent_settings_writers_keep_every_key(tmp_path, monkeypatch):
    # a GUI saving its whole config while CLIs record launches must never lose
    # keys: no writer may see a truncated file and start from an empty dict
    import threading

    config_file = tmp_path / "settings.json"
    monkeypatch.setattr(settings, "CONFIG_DIR", tmp_path)
    monkeypatch.setattr(settings, "CONFIG_FILE", config_file)
    gui_config = dict(settings.DEFAULTS, keep_versions=7)
    settings.save(gui_config)

    def gui():
        for _ in range(200):
            settings.save(gui_config)

    def cli(n):
        for i in range(200):
            assert settings.record_last_build({}, tmp_path / f"build-{n}-{i}")

    threads = [threading.Thread(target=gui)] + [threading.Thread(target=cli, args=(n,)) for n in range(3)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert json.loads(config_file.read_text())["keep_versions"] == 7
    assert not list(tmp_path.glob(".settings-*.json"))  # no temp files left behind


def test_saving_preferences_keeps_newer_last_build(tmp_path, monkeypatch):
    config_file = tmp_path / "settings.json"
    monkeypatch.setattr(settings, "CONFIG_DIR", tmp_path)
    monkeypatch.setattr(settings, "CONFIG_FILE", config_file)
    settings.record_last_build({}, tmp_path / "build-a")
    gui = settings.load()                                # GUI starts with A
    settings.record_last_build({}, tmp_path / "build-b")  # then the CLI runs B
    gui["branch_filter"] = "stable"                      # and the GUI saves a preference
    settings.save(gui)
    stored = json.loads(config_file.read_text())
    assert stored["last_build"] == str(tmp_path / "build-b")
    assert stored["branch_filter"] == "stable"
    assert gui["last_build"] == str(tmp_path / "build-b")  # caller brought up to date
