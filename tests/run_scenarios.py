"""Runs PluginUpdater on real servers with a local HTTP server instead of GitHub.

Every scenario gets its own copy of the server, so they run at the same time. The large files are hard links.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WINDOWS = os.name == "nt"
SCENARIOS = []
START = 4  # seconds the updater needs for its first check, the script starts after all configs
MAP = "server changelevel de_dust"
MAP_BACK = "server changelevel de_dust2"
CHECK = "server amx_plugin_updater check"
LIST = "server amx_plugin_updater list"
INSTALL = "server amx_plugin_updater install"


def scenario(function):
    SCENARIOS.append(function)
    return function


class Handler(SimpleHTTPRequestHandler):
    """Redirects every request once, like GitHub does."""

    def do_GET(self):
        if self.path.startswith("/slow/"):
            time.sleep(2)
            self.path = self.path.removeprefix("/slow")
        if self.path.startswith("/files/"):
            self.path = self.path.removeprefix("/files")
            return super().do_GET()
        self.send_response(302)
        self.send_header("Location", "/files" + self.path)
        self.end_headers()

    def log_message(self, *_):
        pass


class Server:
    def __init__(self, name, args, port, http):
        self.name, self.args, self.port, self.http = name, args, port, http
        self.path = args.work / "servers" / name
        self.web = args.work / "web" / name
        self.game = self.path / "cstrike"
        self.amxx = self.game / "addons/amxmodx"
        self.data = self.amxx / "data/plugin_updater"
        self.errors, self.plugins, self.console, self.runs, self.last_run = [], [], "", 0, "the server was not started"
        self.own = {}
        self.expected_errors = ()
        self.debug = True

        shutil.rmtree(self.path, ignore_errors=True)
        shutil.rmtree(self.web, ignore_errors=True)
        self.web.mkdir(parents=True)
        # Only the large files that the server just reads are shared
        shared = lambda a, b: os.link(a, b) if Path(a).suffix in (".bsp", ".wad", ".mdl", ".wav", ".spr") else shutil.copy2(a, b)
        # Steam puts links to files that do not exist into the Linux server
        shutil.copytree(args.server, self.path, symlinks=True, copy_function=shared)
        shutil.rmtree(self.amxx / "logs", ignore_errors=True)
        (self.amxx / "logs").mkdir()

        (self.game / "server.cfg").write_text("mp_timelimit 0\n")
        (self.game / "test_url.txt").write_text(f"{http}/{name}")
        # If only some of the modules with Metamod hooks are here, the server sometimes crashes at the start
        (self.amxx / "configs/modules.ini").write_text("fakemeta\nreapi\neasy_http\n")
        shutil.copy2(ROOT / "addons/amxmodx/data/lang/plugin_updater.txt", self.amxx / "data/lang")
        self.install("driver", args.tests / "driver.amxx")
        self.install("plugin_updater", args.tests / "plugin_updater_local.amxx")

    def install(self, name, source, lang=None):
        shutil.copy2(source, self.amxx / f"plugins/{name}.amxx")
        if lang is not None:
            self.lang(name).write_text(f"[en]\nSAMPLE_TEXT = {lang}\n")
        if name not in self.plugins:
            self.plugins.append(name)
            # The dictionary of the server owner, no scenario may touch it
            own = self.amxx / f"data/lang/{name}_custom.txt"
            own.write_text(f"[en]\nSAMPLE_OWN = {name}\n")
            os.utime(own, (1600000000, 1600000000))
            self.own[own] = own.read_bytes()

    def sample(self, name, version="1.0.0", lang="old"):
        self.install(name, self.args.tests / f"sample_{version}.amxx", lang)

    def prepare_upload(self, name, version=None, lang=None):
        """Files for the command "upload" of the driver. Without a version only the language file is replaced."""
        directory = self.game / "upload"
        directory.mkdir(exist_ok=True)
        if version:
            shutil.copy2(self.args.tests / f"sample_{version}.amxx", directory / f"{name}.amxx")
        if lang:
            path = directory / f"{name}.txt"
            path.write_text(f"[en]\nSAMPLE_TEXT = {lang}\n")
            # AMX Mod X reads a language file again only if its time in seconds is another one
            os.utime(path, (time.time() - 60,) * 2)

    def lang(self, name):
        return self.amxx / f"data/lang/{name}.txt"

    def release(self, name, version, build=None, change=None, files=("amxx", "txt"), listed=True):
        """Publishes a release. The change function may spoil the manifest or the files. The CI does not put a fix of an old
        version in the place of the latest release and lists the newest version for every first number in versions.json."""
        repository = self.web / name.replace("_", "-") / "releases"
        assets = {f"{name}.amxx": Path(build or self.args.tests / f"sample_{version}.amxx").read_bytes()}
        if "txt" in files:
            assets[f"{name}.txt"] = b"[en]\nSAMPLE_TEXT = new\n"
        directories = {"amxx": "plugins", "txt": "data/lang"}
        manifest = {"schema": 1, "plugin": name, "version": version, "files": [
            {"path": f"{directories[asset.split('.')[1]]}/{asset}", "asset": asset, "size": len(data),
             "sha256": hashlib.sha256(data).hexdigest()} for asset, data in assets.items()]}
        if change:
            change(manifest, assets)
        number = lambda text: [int(part) for part in text.split(".")]
        versions = sorted({path.name[1:] for path in repository.glob("download/v*")} | {version}, key=number)
        if listed:
            (repository / "download/dev").mkdir(parents=True, exist_ok=True)
            newest = list({number(text)[0]: text for text in versions}.values())
            (repository / "download/dev/versions.json").write_text(json.dumps({"schema": 1, "plugin": name, "versions": newest}))
        directories = [repository / f"download/v{version}"] + ([repository / "latest/download"] if version == versions[-1] else [])
        for directory in directories:
            shutil.rmtree(directory, ignore_errors=True)
            directory.mkdir(parents=True)
            text = manifest if isinstance(manifest, str) else json.dumps(manifest, indent=2)
            (directory / "manifest.json").write_text(manifest.get("raw", text) if isinstance(manifest, dict) else text)
        for asset, data in assets.items():
            (repository / f"download/v{version}" / asset).write_bytes(data)

    def config(self, **cvars):
        directory = self.amxx / "configs/plugins"
        directory.mkdir(exist_ok=True)
        (directory / "plugin_updater.cfg").write_text("".join(f'{name} "{value}"\n' for name, value in cvars.items()))

    def run(self, *script, kill_when=None, limit=100):
        """Starts the server and runs the script. With kill_when the server dies as soon as the function returns True."""
        (self.game / "test_script.txt").write_text("\n".join(script) + "\n")
        plugins = [f"{name}.amxx{' debug' if self.debug else ''}" for name in self.plugins]
        (self.amxx / "configs/plugins.ini").write_text("\n".join(plugins) + "\n")

        options = f"-console -condebug -game cstrike -insecure -nomaster -port {self.port} +ip 127.0.0.1 +sv_lan 1 +maxplayers 32 +map de_dust2"
        log = self.path / f"output{self.runs}.txt"
        # On Windows the text goes to the console window, but the engine writes it to this file too
        consoles = [self.path / "qconsole.log", self.game / "qconsole.log"]
        for console in consoles:
            console.unlink(missing_ok=True)
        self.runs += 1
        if WINDOWS:
            info = subprocess.STARTUPINFO()
            info.dwFlags, info.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 0
            process = subprocess.Popen(rf"cmd /c .\hlds.exe {options} > {log.name} 2>&1", cwd=self.path, startupinfo=info,
                                       creationflags=subprocess.CREATE_NEW_CONSOLE)
        else:
            environment = {**os.environ, "LD_LIBRARY_PATH": ".", "HOME": str(self.args.work / "home")}
            process = subprocess.Popen(["./hlds_linux", *options.split()], cwd=self.path, env=environment,
                                       stdin=subprocess.DEVNULL, stdout=log.open("wb"), stderr=subprocess.STDOUT)
        end = time.monotonic() + limit
        while process.poll() is None:
            killed = kill_when and kill_when()
            if killed or time.monotonic() > end:
                if WINDOWS:
                    subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"], capture_output=True)
                else:
                    process.kill()
                process.wait()
                self.check(killed, "the server stops by itself")
                break
            time.sleep(0.1)
        output = "".join(p.read_text("utf-8", "replace") for p in (log, *consoles) if p.exists())
        self.console += output
        self.last_run = f"exit code {process.returncode}, end of the output:\n" + "\n".join(output.splitlines()[-25:])

    # Results

    def check(self, passed, text):
        if not passed:
            self.errors.append(text)

    def text(self, path):
        path = self.game / path
        return path.read_text("utf-8", "replace") if path.exists() else ""

    def log(self):
        return "".join(p.read_text("utf-8", "replace") for p in sorted((self.amxx / "logs").glob("L*.log")))

    def logged(self, text):
        self.check(text in self.log(), f"log has: {text}")

    def not_logged(self, text):
        self.check(text not in self.log(), f"log does not have: {text}")

    def printed(self, text):
        self.check(text in self.console, f"console has: {text}")

    def started(self, name, *versions):
        """Checks which versions ran, one for every map."""
        lines = [line.split(" ", 1)[1] for line in self.text("sample.log").splitlines() if line.split(" ")[0] == name]
        self.check(lines == list(versions), f"{name} started as {list(versions)}, got {lines}")

    def started_versions(self, name, *versions):
        """The same without the texts. All samples have one language key, and AMX Mod X reads only changed files again,
        so after a map change the text may be from another sample."""
        lines = [line.split(" ")[1] for line in self.text("sample.log").splitlines() if line.split(" ")[0] == name]
        self.check(lines == list(versions), f"{name} started as {list(versions)}, got {lines}")

    def is_installed(self, name, version, lang):
        source = self.args.tests / f"sample_{version}.amxx"
        self.check((self.amxx / f"plugins/{name}.amxx").read_bytes() == source.read_bytes(), f"{name}.amxx is {version}")
        self.check(f"SAMPLE_TEXT = {lang}" in self.lang(name).read_text(), f"{name}.txt is {lang}")

    def state(self, name=None):
        state = json.loads((self.data / "state.json").read_text("utf-8"))
        return state["plugins"].get(name, {}) if name else state

    def finish(self):
        for own, data in self.own.items():
            self.check(own.exists() and own.read_bytes() == data and own.stat().st_mtime == 1600000000, f"{own.name} is not touched")
        self.check(set(self.path.rglob("*_custom.txt")) == set(self.own), "there are no copies of the dictionaries of the server owner")
        for path in (self.amxx / "logs").glob("error_*.log"):
            for line in path.read_text("utf-8", "replace").splitlines():
                noise = "Start of error session" in line or "Info (map" in line
                self.check(noise or any(text in line for text in self.expected_errors), f"no errors in the log: {line}")


@scenario
def reports_only_by_default(s):
    s.debug = False
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.sample("pu_dev", "1.1.0-dev")
    s.release("pu_dev", "1.1.1", s.args.tests / "sample_1.1.0.amxx")
    s.run(f"wait {START}", "bot l say hello", "wait 3", LIST, MAP, f"wait {START}")
    s.started("pu_sample", "1.0.0 old", "1.0.0 old")
    s.is_installed("pu_sample", "1.0.0", "old")
    s.logged("pu_sample: 1.1.0 is available, installed 1.0.0")
    s.logged("pu_dev: 1.1.1 is available, installed 1.1.0+a1b2c3d")
    s.not_logged("is downloaded")
    s.check("\x01[\x04PluginUpdater\x01] \x03pu_sample 1.1.0 is available. Console command: amx_plugin_updater" in s.text("chat.log"), "an admin sees the update in the chat")
    s.printed("pu_sample 1.0.0: pu_sample 1.1.0 is available")
    config = s.text("addons/amxmodx/configs/plugins/plugin_updater.cfg")
    for line in ('pu_check_interval "24"', 'pu_auto_install "0"', 'pu_exclude ""', 'pu_access "l"', 'pu_tag "PluginUpdater"'):
        s.check(line in config, f"config has {line}")
    s.check(abs(s.state()["last_check"] - time.time()) < 120, "the time of the check is saved")
    s.not_logged("Looking for updates")
    s.not_logged("the latest release has no manifest.json")
    s.check(s.log().count("pu_sample: 1.1.0 is available") == 1, "the next map does not check again")


@scenario
def installs_and_rolls_back(s):
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.config(pu_auto_install=1)
    s.run(f"wait {START}", MAP, f"wait {START}", "bot l say hello", "wait 3", "server amx_plugin_updater rollback pu_sample",
          "server amx_plugin_updater rollback pu_sample", MAP_BACK, f"wait {START}", "server amx_plugin_updater install all", "wait 3")
    s.started("pu_sample", "1.0.0 old", "1.1.0 new", "1.0.0 old")
    s.is_installed("pu_sample", "1.0.0", "old")
    s.logged("1.0.0 is replaced with 1.1.0, requested by the automatic check")
    s.logged("pu_sample: 1.1.0 has started, 1.0.0 is kept for a rollback")
    s.logged("pu_sample: 1.1.0 is rolled back to 1.0.0 by the server console")
    s.check("pu_sample is updated to 1.1.0" in s.text("chat.log"), "an admin is told about the installed update")
    s.printed("pu_sample: version 1.0.0 is restored and will work on the next map")
    s.printed("pu_sample: there is no previous version to restore")
    s.check(s.log().count("is downloaded") == 1, "a version that was rolled back is not installed with all")
    s.logged("pu_sample: 1.1.0 did not start or was rolled back, it is installed only by its name")

    s.run(f"wait {START}", "server amx_plugin_updater install pu_sample", "wait 3", MAP, f"wait {START}")
    s.started("pu_sample", "1.0.0 old", "1.1.0 new", "1.0.0 old", "1.0.0 old", "1.1.0 new")
    s.is_installed("pu_sample", "1.1.0", "new")
    s.logged("requested by the server console")

    # The rolled back version is still loaded, but the list and the next installation know what is in place
    s.console = ""
    s.run(f"wait {START}", "server amx_plugin_updater rollback pu_sample", LIST, "server amx_plugin_updater install pu_sample", "wait 3", LIST)
    s.printed("pu_sample 1.0.0: pu_sample: version 1.0.0 is restored and will work on the next map")
    s.printed("pu_sample 1.0.0: pu_sample 1.1.0 is downloaded and will be installed when the map changes")
    s.check("pu_sample 1.1.0: " not in s.console, "the new version is not shown before it is installed")
    s.is_installed("pu_sample", "1.1.0", "new")
    s.check(s.state("pu_sample")["previous"] == "1.0.0", "the right version is kept for a rollback")
    s.run(f"wait {START}", LIST)
    s.printed("pu_sample 1.1.0: the latest version is installed")


@scenario
def refuses_a_dictionary_of_the_server_owner(s):
    def add(manifest, assets):
        data = b"[en]\nSAMPLE_OWN = new\n"
        assets["pu_added_custom.txt"] = data
        manifest["files"].append({"path": "data/lang/pu_added_custom.txt", "asset": "pu_added_custom.txt", "size": len(data),
                                  "sha256": hashlib.sha256(data).hexdigest()})

    def replace(manifest, assets):
        manifest["files"][1]["path"] = "data/lang/pu_replaced_custom.txt"

    s.config(pu_auto_install=1)
    for name, change in (("pu_added", add), ("pu_replaced", replace)):
        s.sample(name)
        s.release(name, "1.1.0", change=change)
    s.run(f"wait {START}", MAP, f"wait {START}")
    for name in ("pu_added", "pu_replaced"):
        s.is_installed(name, "1.0.0", "old")
        s.logged(f"{name}: manifest.json contains a file that is not allowed: data/lang/{name}_custom.txt")


@scenario
def leaves_other_versions_alone(s):
    s.config(pu_auto_install=1, pu_exclude="other PU_Excluded.amxx")
    s.sample("pu_same", "1.1.0")
    s.release("pu_same", "1.1.0")
    s.sample("pu_dev", "1.1.0-dev")
    s.release("pu_dev", "1.1.0")
    s.sample("pu_older", "1.1.0")
    s.release("pu_older", "1.0.0")
    s.sample("pu_major")
    s.release("pu_major", "2.0.0")
    s.sample("pu_excluded")
    s.release("pu_excluded", "1.1.0")
    s.sample("pu_no_release")
    s.run(f"wait {START}", *(f"server amx_plugin_updater install {name}" for name in ("pu_excluded", "unknown", "../admin")),
          "server amx_plugin_updater install pu_major", "wait 3", LIST, "bot l say hello", "wait 3", MAP, f"wait {START}")
    for name, version in {"pu_same": "1.1.0", "pu_dev": "1.1.0-dev", "pu_older": "1.1.0", "pu_major": "1.0.0", "pu_excluded": "1.0.0"}.items():
        s.is_installed(name, version, "old")
    s.not_logged("is downloaded")
    s.not_logged("pu_excluded:")
    s.logged("Looking for updates, requested by the automatic check")
    s.logged("pu_no_release: the latest release has no manifest.json")
    for text in ("pu_major 1.0.0: pu_major 2.0.0 is available, a major version", "/pu-major/releases",
                 "pu_same 1.1.0: the latest version is installed", "pu_dev 1.1.0+a1b2c3d: the latest version is installed",
                 "pu_older 1.1.0: the latest version is installed", "pu_excluded 1.0.0: excluded in the pu_exclude setting",
                 "pu_no_release 1.0.0: no information about releases", "unknown: there is no such plugin", "../admin: there is no such plugin"):
        s.printed(text)
    s.check("pu_major 2.0.0 is available, a major version" in s.text("chat.log"), "an admin sees the major version in the chat")


@scenario
def offers_the_regular_version_first(s):
    for name in ("pu_both", "pu_all"):
        s.sample(name)
        s.release(name, "1.1.0")
        s.release(name, "2.0.0")
    s.run(f"wait {START}", LIST, "bot l say hello", "wait 3", f"{INSTALL} pu_both", "wait 3")
    chat = s.text("chat.log")
    s.check("pu_both 1.1.0 is available. Console command" in chat and "2.0.0" not in chat, "the chat offers only the regular version")
    s.printed("pu_both 1.0.0: pu_both 1.1.0 is available")
    s.printed("pu_both 1.0.0: pu_both 2.0.0 is available, a major version")
    s.is_installed("pu_both", "1.1.0", "new")
    s.is_installed("pu_all", "1.0.0", "old")

    s.console = ""
    s.run(f"wait {START}", f"{INSTALL} all", "wait 3", MAP, f"wait {START}", "bot l say hello", "wait 3")
    s.logged("pu_all: 2.0.0 is a major version, it is installed only by its name and number")
    s.printed("amx_plugin_updater install pu_all 2.0.0")
    s.is_installed("pu_all", "1.1.0", "new")
    s.is_installed("pu_both", "1.1.0", "new")
    s.check("pu_all 2.0.0 is available, a major version" in s.text("chat.log"), "the major version is offered after the regular one")


@scenario
def installs_only_regular_versions_silently(s):
    s.config(pu_auto_install=1)
    s.sample("pu_both")
    s.release("pu_both", "1.1.0")
    s.release("pu_both", "2.0.0")
    s.sample("pu_fix")
    s.release("pu_fix", "2.0.0")
    s.release("pu_fix", "1.1.0")  # a fix for those who stay with the old version
    s.run(f"wait {START}", MAP, f"wait {START}", CHECK, "wait 3", "bot l say hello", "wait 3", MAP_BACK, f"wait {START}")
    for name in ("pu_both", "pu_fix"):
        s.started(name, "1.0.0 old", "1.1.0 new", "1.1.0 new")
        s.logged(f"{name}: 1.0.0 is replaced with 1.1.0, requested by the automatic check")
        s.check(f"{name} 2.0.0 is available, a major version" in s.text("chat.log"), f"an admin is told about {name} 2.0.0")


@scenario
def installs_a_major_version_by_its_number(s):
    s.sample("pu_major")
    s.release("pu_major", "2.0.0")
    s.run(f"wait {START}", f"{INSTALL} pu_major", "wait 3", f"{INSTALL} pu_major 3.0.0", "wait 3", f"{INSTALL} pu_major v2", f"{INSTALL} all 2.0.0", MAP, f"wait {START}")
    s.not_logged("downloading")
    for text in ("pu_major 1.0.0: pu_major 2.0.0 is available, a major version", "/pu-major/releases", "Settings or requirements may have changed",
                 "  amx_plugin_updater install pu_major 2.0.0", "amx_plugin_updater <check | list"):
        s.printed(text)
    s.logged("pu_major: 3.0.0 is not among the versions that can be installed now")

    # The admin has read about 2.0.0, and in the meantime there is a newer one: it needs a new warning
    s.release("pu_major", "2.1.0")
    s.console = ""
    s.run(f"wait {START}", f"{INSTALL} pu_major 2.0.0", "wait 3")
    s.not_logged("downloading")
    s.logged("pu_major: 2.0.0 is not among the versions that can be installed now")
    s.printed("  amx_plugin_updater install pu_major 2.1.0")
    s.run(f"wait {START}", f"{INSTALL} pu_major 2.1.0", "wait 3", LIST, MAP, f"wait {START}", "server amx_plugin_updater rollback pu_major", LIST, MAP_BACK, f"wait {START}")
    s.logged("Looking for updates to install: pu_major 2.1.0, requested by the server console")
    s.printed("pu_major 2.1.0 is downloaded and will be installed when the map changes")
    s.logged("pu_major: 1.0.0 is replaced with 2.1.0, requested by the server console")
    s.printed("pu_major: version 1.0.0 is restored and will work on the next map")
    s.started("pu_major", "1.0.0 old", "1.0.0 old", "1.0.0 old", "1.0.0 old", "2.1.0 new", "1.0.0 old")


@scenario
def keeps_the_confirmed_major_version(s):
    s.config(pu_auto_install=1)
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.release("pu_sample", "2.0.0")
    s.run(f"wait {START}", f"{INSTALL} pu_sample 2.0.0", "wait 3", CHECK, "wait 3", f"{INSTALL} all", "wait 3", f"{INSTALL} pu_sample", "wait 3", MAP, f"wait {START}")
    s.check(s.log().count("downloading 1.1.0") == 1, "the regular version is downloaded only before the confirmation")
    s.started("pu_sample", "1.0.0 old", "2.0.0 new")


@scenario
def keeps_the_requested_update(s):
    """The automatic check finds a newer version, but it cannot be downloaded. What the admin has asked for is still installed."""
    s.config(pu_check_interval=0)
    downloaded = lambda: (s.data / "state.json").exists() and '"downloaded"' in s.text(s.data / "state.json")
    for name in ("pu_sample", "pu_auto"):
        s.sample(name)
        s.release(name, "1.1.0")
    s.run(f"wait {START}", f"{INSTALL} pu_sample", "wait 60", kill_when=downloaded)
    for name in ("pu_sample", "pu_auto"):
        s.release(name, "1.2.0", s.args.tests / "sample_2.0.0.amxx", change=lambda manifest, assets: assets.popitem())
    s.config(pu_auto_install=1)
    s.run(f"wait {START}", LIST, MAP, f"wait {START}")
    s.logged("Looking for updates, requested by the automatic check")
    s.logged("pu_sample: 1.2.0 is available, installed 1.0.0")
    s.logged("pu_auto: downloading 1.2.0")
    s.not_logged("pu_sample: downloading 1.2.0")
    s.printed("pu_sample 1.1.0 is downloaded and will be installed when the map changes")
    s.logged("pu_sample: 1.0.0 is replaced with 1.1.0, requested by the server console")
    s.started_versions("pu_sample", "1.0.0", "1.0.0", "1.1.0")


@scenario
def remembers_every_rejected_version(s):
    s.expected_errors = ("pu_sample", "broken on purpose", "is setting itself as failed", "plugin_init", "forced exit")
    s.config(pu_auto_install=1)
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0", s.args.tests / "sample_fails.amxx")
    s.release("pu_sample", "2.0.0", s.args.tests / "sample_1.1.0.amxx")  # says that it is another version
    s.run(f"wait {START}", MAP, f"wait {START}", f"{INSTALL} pu_sample 2.0.0", "wait 3", MAP_BACK, f"wait {START}", "bot l say hello", "wait 3",
          CHECK, "wait 3", MAP, f"wait {START}")
    s.logged("pu_sample: 1.1.0 is rejected: the new version did not start")
    s.logged("pu_sample: 2.0.0 is rejected: the new version did not start")
    s.check(s.log().count("downloading 1.1.0") == 1, "the rejected regular version is not installed again")
    s.check("pu_sample 2.0.0 did not start" in s.text("chat.log"), "an admin is told that the major version did not start")
    s.is_installed("pu_sample", "1.0.0", "old")


@scenario
def works_without_the_list_of_versions(s):
    s.config(pu_auto_install=1)
    s.sample("pu_regular")
    s.release("pu_regular", "1.1.0", listed=False)
    s.sample("pu_major")
    s.release("pu_major", "2.0.0", listed=False)
    s.run(f"wait {START}", LIST, MAP, f"wait {START}", f"{INSTALL} pu_major 2.0.0", "wait 3", MAP_BACK, f"wait {START}")
    s.printed("  amx_plugin_updater install pu_major 2.0.0")
    s.logged("pu_regular: 1.1.0 has started")
    s.logged("pu_major: 2.0.0 has started")
    s.is_installed("pu_regular", "1.1.0", "new")
    s.is_installed("pu_major", "2.0.0", "new")


@scenario
def refuses_bad_lists_of_versions(s):
    cases = {
        "list_schema": ({"schema": 2}, "versions.json has an unknown format, update PluginUpdater first"),
        "list_name": ({"plugin": "admin"}, "versions.json is not valid"),
        "list_path": ({"versions": ["1.1.0/../../x"]}, "versions.json is not valid"),
        "list_dev": ({"versions": ["1.1.0", "2.0.0+a1b2c3d"]}, "versions.json is not valid"),
        "list_number": ({"versions": [2]}, "versions.json is not valid"),
        "list_text": ({"versions": "1.1.0"}, "versions.json is not valid"),
        "list_no_release": ({"versions": ["1.2.0"]}, "download failed: HTTP 404"),
    }
    s.config(pu_auto_install=1)
    for name, (change, _) in cases.items():
        s.sample(name)
        s.release(name, "1.1.0")
        path = s.web / name.replace("_", "-") / "releases/download/dev/versions.json"
        path.write_text(json.dumps({**json.loads(path.read_text()), **change}))
    s.sample("list_other")  # the manifest is not from the release that is in the list
    s.release("list_other", "1.1.0", change=lambda manifest, assets: manifest.update(version="1.0.5"))
    cases["list_other"] = ({}, "manifest.json is not valid")
    s.run(f"wait {START}", "wait 3", LIST, MAP, f"wait {START}")
    for name, (_, text) in cases.items():
        s.check(any(f"{name}: " in line and text in line for line in s.log().splitlines()), f"log has: {name}: {text}")
        s.started(name, "1.0.0 old", "1.0.0 old")
    s.not_logged("downloading")
    s.printed("list_schema 1.0.0: update PluginUpdater first")


@scenario
def continues_after_an_older_updater(s):
    """The state file and the config are from PluginUpdater 1.0.1."""
    (s.data / "backup").mkdir(parents=True)
    old = {"stage": "", "unknown_format": 0, "requested_by": "the automatic check", "automatic": "1", "files": 3}
    for name in ("pu_known", "pu_by_hand", "pu_rollback"):
        shutil.copy2(s.args.tests / "sample_1.0.0.amxx", s.data / f"backup/{name}.amxx")
        (s.data / f"backup/{name}.txt").write_text("[en]\nSAMPLE_TEXT = old\n")
    s.sample("pu_known")
    s.release("pu_known", "1.1.0")
    s.release("pu_known", "2.0.0")
    s.sample("pu_by_hand", "2.0.0", "by hand")
    s.sample("pu_rollback", "1.1.0", "new")
    state = {"last_check": int(time.time()), "starting": 0, "plugins": {
        "pu_known": {**old, "latest": "2.0.0", "blocked": "1.1.0"},
        "pu_by_hand": {**old, "latest": "2.0.0", "target": "1.1.0", "previous": "1.0.0"},
        "pu_rollback": {**old, "latest": "1.1.0", "target": "1.1.0", "previous": "1.0.0"}}}
    (s.data / "state.json").write_text(json.dumps(state))
    s.config(pu_check_interval=24, pu_auto_install=1, pu_exclude="", pu_access="l", pu_tag="PluginUpdater")
    s.run(f"wait {START}", LIST, "server amx_plugin_updater rollback pu_by_hand", "server amx_plugin_updater rollback pu_rollback", CHECK, "wait 3", MAP, f"wait {START}")
    s.printed("pu_known 1.0.0: pu_known 2.0.0 is available, a major version")
    s.printed("pu_by_hand: there is no previous version to restore")
    s.is_installed("pu_by_hand", "2.0.0", "by hand")
    s.is_installed("pu_rollback", "1.0.0", "old")
    s.not_logged("downloading")  # 1.1.0 was rolled back before, 2.0.0 is not confirmed
    s.logged("pu_known: 1.1.0 is available")
    s.run(f"wait {START}", "bot l say hello", "wait 3")
    chat = s.text("chat.log")
    s.check("pu_known 2.0.0 is available, a major version" in chat and "pu_known 1.1.0" not in chat, "an admin who has rolled back 1.1.0 is told about 2.0.0")


@scenario
def does_not_roll_back_an_excluded_plugin(s):
    s.config(pu_auto_install=1)
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.run(f"wait {START}", MAP, f"wait {START}")
    s.config(pu_auto_install=1, pu_exclude="pu_sample")
    s.run(f"wait {START}", "server amx_plugin_updater rollback pu_sample", MAP, f"wait {START}", "server pu_exclude none",
          "server amx_plugin_updater rollback pu_sample", MAP_BACK, f"wait {START}")
    refused, allowed = s.console.find("\nexcluded in the pu_exclude setting"), s.console.find("pu_sample: version 1.0.0 is restored")
    s.check(0 <= refused < allowed, "the rollback is refused only while the plugin is excluded")
    s.started("pu_sample", "1.0.0 old", "1.1.0 new", "1.1.0 new", "1.1.0 new", "1.0.0 old")


@scenario
def does_not_roll_back_files_installed_by_hand(s):
    s.config(pu_auto_install=1)
    s.sample("pu_hand")
    s.release("pu_hand", "1.1.0")
    s.run(f"wait {START}", MAP, f"wait {START}")
    s.is_installed("pu_hand", "1.1.0", "new")
    s.sample("pu_hand", "2.0.0", "by hand")
    s.run(f"wait {START}", "server amx_plugin_updater rollback pu_hand", MAP, f"wait {START}")
    s.printed("pu_hand: there is no previous version to restore")
    s.is_installed("pu_hand", "2.0.0", "by hand")


@scenario
def keeps_files_uploaded_before_the_end_of_the_map(s):
    s.expected_errors = ("pu_gone",)
    s.config(pu_auto_install=1)
    for name in ("pu_hand", "pu_lang", "pu_gone", "pu_late"):
        s.sample(name)
        if name != "pu_late":
            s.release(name, "1.1.0")
    s.prepare_upload("pu_hand", "2.0.0", "by hand")
    s.prepare_upload("pu_lang", lang="changed")
    s.run(f"wait {START}", LIST, "upload pu_hand", "upload pu_lang", "delete pu_gone", "server echo UPLOADED", LIST, MAP, f"wait {START}", LIST)
    s.started_versions("pu_hand", "1.0.0", "2.0.0")
    s.is_installed("pu_hand", "2.0.0", "by hand")
    s.logged("pu_hand: the plugin was replaced by hand, 1.1.0 is not installed")
    # On Linux the output is there twice, from the console and from its file, so only the end of it is later for sure
    before, after = s.console.rsplit("UPLOADED", 1)
    s.check("pu_hand 1.1.0 is downloaded and will be installed" in before, "the update was going to be installed")
    s.check("pu_hand 1.1.0 is downloaded and will be installed" not in after, "the list does not promise it after the upload")
    s.check("pu_hand 2.0.0: the latest version is installed" in after, "the uploaded version works on the next map")
    s.check(not (s.data / "backup/pu_hand.amxx").exists() and not (s.data / "download/pu_hand.amxx").exists(), "nothing is left of the update")
    s.check(not (s.amxx / "plugins/pu_gone.amxx").exists(), "a deleted plugin does not come back")

    # A changed language file does not stop an update, it goes to the backup
    s.is_installed("pu_lang", "1.1.0", "new")
    s.check("changed" in s.text(s.data / "backup/pu_lang.txt"), "the changed language file is in the backup")

    # Nothing is known about the uploaded file until it starts, so there is nothing to download over it
    s.release("pu_late", "1.1.0")
    s.prepare_upload("pu_late", "1.0.0", "by hand")
    with (s.game / "upload/pu_late.amxx").open("ab") as file:
        file.write(b"\0")  # built by the owner from the same version
    s.run(f"wait {START}", "upload pu_late", f"{INSTALL} pu_late", "wait 3", MAP, f"wait {START}", f"{INSTALL} pu_late", "wait 3", MAP_BACK, f"wait {START}")
    s.logged("pu_late: the plugin was replaced by hand, 1.1.0 is not downloaded until the next map")
    s.started_versions("pu_late", "1.0.0", "1.0.0", "1.0.0", "1.0.0", "1.1.0")


@scenario
def does_not_roll_back_files_uploaded_after_the_update(s):
    s.config(pu_auto_install=1)
    for name in ("pu_hand", "pu_lang", "pu_built"):
        s.sample(name)
        s.release(name, "1.1.0")
    s.prepare_upload("pu_hand", "2.0.0", "by hand")
    s.prepare_upload("pu_lang", lang="changed")
    s.run(f"wait {START}", MAP, f"wait {START}", "upload pu_hand", "server amx_plugin_updater rollback pu_hand",
          "upload pu_lang", "server amx_plugin_updater rollback pu_lang", MAP_BACK, f"wait {START}")
    s.started_versions("pu_hand", "1.0.0", "1.1.0", "2.0.0")
    s.is_installed("pu_hand", "2.0.0", "by hand")
    s.logged("pu_hand: the plugin was replaced by hand, nothing is restored")
    s.printed("pu_hand: there is no previous version to restore")

    # A changed language file does not stop a rollback, but it is not deleted
    s.is_installed("pu_lang", "1.0.0", "old")
    s.check("changed" in s.text(s.data / "backup/pu_lang.txt"), "the changed language file is in the backup")

    # The owner has built the same version. In the meantime another update was downloaded and cancelled
    built = (s.args.tests / "sample_1.1.0.amxx").read_bytes() + b"\0"
    (s.amxx / "plugins/pu_built.amxx").write_bytes(built)
    s.release("pu_built", "1.2.0", s.args.tests / "sample_2.0.0.amxx")
    s.run(f"wait {START}", f"{INSTALL} pu_built", "wait 3", "server amx_plugin_updater rollback pu_built", "server amx_plugin_updater rollback pu_built", MAP, f"wait {START}")
    s.printed("pu_built: the update to 1.2.0 is cancelled")
    s.printed("pu_built: there is no previous version to restore")
    s.check((s.amxx / "plugins/pu_built.amxx").read_bytes() == built, "the file that the owner has built is in place")
    s.started_versions("pu_built", "1.0.0", "1.1.0", "1.1.0", "1.1.0", "1.1.0")


@scenario
def keeps_files_replaced_while_the_server_was_off(s):
    s.expected_errors = ("pu_gone", "pu_fails", "broken on purpose", "is setting itself as failed", "plugin_init", "forced exit")
    s.config(pu_auto_install=1)
    names = ("pu_hand", "pu_old_state", "pu_gone", "pu_fails", "pu_sample")
    for name in names:
        s.sample(name)
        s.release(name, "1.1.0", s.args.tests / "sample_fails.amxx" if name == "pu_fails" else None)
    s.run(f"wait {START}")
    for name in names:
        s.check(s.state(name)["stage"] == "installed", f"{name} is updated when the server stops")
    s.sample("pu_hand", "2.0.0", "by hand")
    s.sample("pu_old_state", "2.0.0", "by hand")
    (s.amxx / "plugins/pu_gone.amxx").unlink()
    s.lang("pu_fails").write_text("[en]\nSAMPLE_TEXT = changed\n")
    # PluginUpdater 1.0.1 wrote less
    state = s.state()
    state["plugins"]["pu_old_state"] = {key: value for key, value in state["plugins"]["pu_old_state"].items() if "installed" not in key}
    (s.data / "state.json").write_text(json.dumps(state))
    s.run(f"wait {START}", LIST, "server amx_plugin_updater rollback pu_hand", MAP, f"wait {START}")
    for name in ("pu_hand", "pu_old_state"):
        s.started_versions(name, "1.0.0", "2.0.0", "2.0.0")
        s.is_installed(name, "2.0.0", "by hand")
        s.logged(f"{name}: the plugin was replaced by hand, the update to 1.1.0 is forgotten")
        s.not_logged(f"{name}: 1.1.0 is rejected")
        s.printed(f"{name} 2.0.0: the latest version is installed")
    s.check(not (s.amxx / "plugins/pu_gone.amxx").exists(), "a deleted plugin does not come back")

    # The new version is broken, whatever is in its language file
    s.is_installed("pu_fails", "1.0.0", "old")
    s.check("changed" in s.text(s.data / "backup/pu_fails.txt"), "the changed language file is in the backup")
    s.logged("pu_sample: 1.1.0 has started, 1.0.0 is kept for a rollback")


@scenario
def refuses_bad_releases(s):
    check_bad_releases(s, listed=True)


@scenario
def refuses_bad_releases_without_the_list(s):
    check_bad_releases(s, listed=False)


def check_bad_releases(s, listed):
    def files(index, **values):
        return lambda manifest, assets: manifest["files"][index].update(values)

    def damage(extension):
        def change(manifest, assets):
            name = next(n for n in assets if n.endswith(extension))
            assets[name] = assets[name][:-1] + b"?"
        return change

    cases = {
        "wrong_plugin_hash": (damage("amxx"), "has a wrong SHA-256"),
        "wrong_lang_hash": (damage("txt"), "has a wrong SHA-256"),
        "no_hash": (files(0, sha256=""), "has a wrong SHA-256"),
        "wrong_size": (files(1, size=1), "has a wrong size"),
        "missing_file": (lambda m, a: a.pop("missing_file.txt"), "download failed: HTTP 404"),
        "other_plugin": (files(0, path="plugins/admin.amxx"), "a file that is not allowed: plugins/admin.amxx"),
        "config_file": (files(1, path="configs/users.ini"), "a file that is not allowed: configs/users.ini"),
        "parent_path": (files(0, path="plugins/../../../server.cfg"), "a file that is not allowed: plugins/../../../server.cfg"),
        "other_asset": (files(0, asset="../../x.amxx"), "a file that is not allowed"),
        "twice": (lambda m, a: m["files"].append(m["files"][0]), "a file that is not allowed"),
        "extra_file": (lambda m, a: m["files"].append({"path": "plugins/evil.amxx", "asset": "evil.amxx", "size": 1, "sha256": ""}), "a file that is not allowed: plugins/evil.amxx"),
        "no_plugin": (lambda m, a: m["files"].pop(0), "does not contain the plugin"),
        "other_name": (lambda m, a: m.update(plugin="admin"), "manifest.json is not valid"),
        "bad_version": (lambda m, a: m.update(version="1.1.0/../../x"), "manifest.json is not valid"),
        "dev_version": (lambda m, a: m.update(version="1.1.0+a1b2c3d"), "manifest.json is not valid"),
        "new_schema": (lambda m, a: m.update(schema=2), "unknown format, update PluginUpdater first"),
        "not_json": (lambda m, a: m.update(raw="<html>"), "manifest.json is not valid"),
        "too_long": (lambda m, a: m.update(raw=json.dumps({**m, "x": "x" * 9000})), "manifest.json is not valid"),
    }
    s.config(pu_auto_install=1)
    before = {}
    for name, (change, _) in cases.items():
        s.sample(name)
        s.release(name, "1.1.0", change=change, listed=listed)
    everything = lambda: {str(p): p.read_bytes() for d in ("plugins", "configs", "data/lang") for p in (s.amxx / d).rglob("*") if p.is_file() and p.name not in ("plugins.ini", "slot32.ini", "cmdaccess.ini")}
    before = everything()
    s.run(f"wait {START}", "wait 3", LIST, MAP, f"wait {START}")
    s.check(everything() == before, "no file is changed")
    for name, (_, text) in cases.items():
        s.check(any(f"{name}: " in line and text in line for line in s.log().splitlines()), f"log has: {name}: {text}")
        s.started(name, "1.0.0 old", "1.0.0 old")
    s.not_logged("is downloaded")
    s.printed("new_schema 1.0.0: update PluginUpdater first")
    s.check(not list((s.data / "backup").iterdir()), "nothing was backed up")


@scenario
def restores_versions_that_do_not_start(s):
    s.expected_errors = ("pu_fails", "pu_missing", "broken on purpose", "is setting itself as failed", "pu_sample_missing_native", "plugin_init", "forced exit")
    s.config(pu_auto_install=1)
    broken = {"pu_fails": "sample_fails.amxx", "pu_missing": "sample_missing-native.amxx", "pu_lies": "sample_1.0.0.amxx"}
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    for name, build in broken.items():
        s.sample(name)
        s.release(name, "1.1.0", s.args.tests / build)
    s.run(f"wait {START}", MAP, f"wait {START}", LIST, "bot l say hello", "wait 3", LIST, "server amx_plugin_updater install all", "wait 3", MAP_BACK, f"wait {START}")
    for name in broken:
        s.is_installed(name, "1.0.0", "old")
        s.logged(f"{name}: 1.1.0 is rejected: the new version did not start")
        s.logged(f"{name}: 1.0.0 is restored and will work from the next map")
        s.check(s.log().count(f"{name}: 1.1.0 is downloaded") == 1, f"{name} is not installed again")
    s.printed("pu_fails 1.0.0: pu_fails 1.1.0 did not start, the previous version is restored")
    s.started("pu_missing", "1.0.0 old", "1.0.0 old")
    s.started("pu_sample", "1.0.0 old", "1.1.0 new", "1.1.0 new")
    s.run(f"wait {START}", "bot l say hello", "wait 3", LIST)
    s.check("pu_fails 1.1.0 did not start, the previous version is restored" in s.text("chat.log"), "an admin is told about the failure")


@scenario
def restores_after_a_crash(s):
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.config(pu_auto_install=1)
    s.run(f"wait {START}", MAP, "wait 60", kill_when=lambda: "1.1.0 new" in s.text("sample.log"))
    s.logged("1.0.0 is replaced with 1.1.0")
    s.not_logged("has started")
    s.run(f"wait {START}", MAP, f"wait {START}")
    s.logged("pu_sample: 1.1.0 is rejected: the server stopped while the map was starting")
    s.is_installed("pu_sample", "1.0.0", "old")
    # The files are restored when the new version is already in memory, it is gone on the next map
    s.started("pu_sample", "1.0.0 old", "1.1.0 new", "1.1.0 old", "1.0.0 old")


@scenario
def keeps_files_replaced_after_a_crash(s):
    s.config(pu_auto_install=1)
    for name in ("pu_newer", "pu_back"):
        s.sample(name)
        s.release(name, "1.1.0")
    s.run(f"wait {START}", MAP, "wait 60", kill_when=lambda: s.text("sample.log").count("1.1.0 new") == 2)
    s.check(s.state()["starting"] == 1, "the server stopped while the map was starting")
    s.sample("pu_newer", "2.0.0", "by hand")
    s.sample("pu_back", "1.0.0", "by hand")
    s.run(f"wait {START}", CHECK, "wait 3", MAP, f"wait {START}")
    s.is_installed("pu_newer", "2.0.0", "by hand")
    s.is_installed("pu_back", "1.0.0", "by hand")
    s.started_versions("pu_newer", "1.0.0", "1.1.0", "2.0.0", "2.0.0")
    s.started_versions("pu_back", "1.0.0", "1.1.0", "1.0.0", "1.0.0")
    s.logged("pu_newer: the plugin was replaced by hand, nothing is restored")
    s.check(s.log().count("pu_back: downloading 1.1.0") == 1, "the version that has crashed the server is not installed again")


@scenario
def recovers_an_interrupted_installation(s):
    s.sample("pu_sample", "1.1.0", "new")
    s.release("pu_sample", "1.1.0")
    for directory in ("download", "backup"):
        (s.data / directory).mkdir(parents=True)
    # The server died after the first of the two files, and while the state file was being replaced
    shutil.copy2(s.args.tests / "sample_1.0.0.amxx", s.data / "backup/pu_sample.amxx")
    s.lang("pu_sample").write_text("[en]\nSAMPLE_TEXT = old\n")
    state = {"last_check": int(time.time()), "plugins": {"pu_sample": {"stage": "installing", "target": "1.1.0", "previous": "1.0.0", "files": 3}}}
    (s.data / "state.json").write_text('{"last_ch')
    (s.data / "state.old").write_text(json.dumps(state))
    s.run(f"wait {START}", MAP, f"wait {START}")
    s.logged("pu_sample: the installation was interrupted")
    s.started("pu_sample", "1.1.0 old", "1.0.0 old")
    s.is_installed("pu_sample", "1.0.0", "old")


@scenario
def recovers_every_step_of_an_installation(s):
    """The server may die between any two files, and the owner may repair the plugin before the next start."""
    s.expected_errors = ("pu_no_plugin",)
    read = lambda version: (s.args.tests / f"sample_{version}.amxx").read_bytes()
    text = lambda word: f"[en]\nSAMPLE_TEXT = {word}\n".encode()
    # What is in place, in the backup and in the download: the plugin and its language file
    cases = {
        "pu_nothing": ("1.0.0", "old", None, None, "1.1.0", "new"),
        "pu_no_plugin": (None, "old", "1.0.0", None, "1.1.0", "new"),
        "pu_no_lang": ("1.1.0", None, "1.0.0", "old", None, "new"),
        "pu_both": ("1.1.0", "new", "1.0.0", "old", None, None),
        "pu_hand": ("2.0.0", "by hand", "1.0.0", "old", None, None),
        "pu_hand_old": ("1.0.0", "new", "1.0.0", "old", None, None),
        "pu_hand_lang": ("1.1.0", "by hand", "1.0.0", "old", None, None),
    }
    states = {}
    for name, files in cases.items():
        s.sample(name)
        s.release(name, "1.1.0")
        for directory, plugin, lang in zip((None, "backup", "download"), files[::2], files[1::2]):
            paths = (s.data / f"{directory}/{name}.amxx", s.data / f"{directory}/{name}.txt") if directory else (s.amxx / f"plugins/{name}.amxx", s.lang(name))
            paths[0].parent.mkdir(parents=True, exist_ok=True)
            for path, data in zip(paths, (plugin and read(plugin), lang and text(lang))):
                path.write_bytes(data) if data else path.unlink(missing_ok=True)
        states[name] = {"stage": "installing", "target": "1.1.0", "installed": "1.1.0", "previous": "1.0.0", "latest": "1.1.0", "files": 3,
                        "sha256_plugin": hashlib.sha256(read("1.1.0")).hexdigest(), "sha256_lang": hashlib.sha256(text("new")).hexdigest()}
    (s.data / "state.json").write_text(json.dumps({"last_check": int(time.time()), "plugins": states}))
    s.run(f"wait {START}", LIST, MAP, f"wait {START}")
    for name in cases:
        s.logged(f"{name}: the installation was interrupted")
        if name == "pu_hand":
            s.is_installed(name, "2.0.0", "by hand")
        else:
            s.is_installed(name, "1.0.0", "old")
    s.logged("pu_hand: the plugin was replaced by hand, nothing is restored")
    s.check("by hand" in s.text(s.data / "backup/pu_hand_lang.txt"), "the changed language file is in the backup")
    # The new version is still loaded, but it is not what will work from the next map
    s.printed("pu_both 1.0.0: pu_both: version 1.0.0 is restored and will work on the next map")
    s.check("pu_both 1.1.0: the latest version is installed" not in s.console, "the list knows that the version is restored")


@scenario
def checks_access(s):
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.config(pu_check_interval=0)
    install = "amx_plugin_updater install pu_sample"
    s.run(f"wait {START}", f"bot z {install}", "wait 2", f"bot abcd {install}", "wait 2", "server pu_access \"\"", f"bot l {install}", "wait 2",
          "server pu_access 0", f"bot abcdefghijklmnopqrstu {install}", "wait 2",
          "server echo ACCESS CHECKED", "server amx_plugin_updater", "server amx_plugin_updater install", "server amx_plugin_updater list",
          "server pu_access l", f"bot l {install}", CHECK, "wait 3", MAP, f"wait {START}")
    s.printed("pu_sample 1.0.0: no information about releases")
    s.printed("amx_plugin_updater <check | list | install <name or all> [version] | rollback <name>>")
    s.check(s.log().count("is available") <= 2 and s.log().count("is downloaded") == 1, "only the admin with the flag starts the installation")
    s.logged("Bot<")
    s.logged("<BOT>")
    admin = s.text("admin_console.log")
    for text in ("You have no access to that command", "Checking for updates", "[PluginUpdater] pu_sample: 1.1.0 is available, installed 1.0.0",
                 "[PluginUpdater] pu_sample: [1/2] pu_sample.amxx, ", "[PluginUpdater] pu_sample: [2/2] pu_sample.txt, 23 bytes, SHA-256 matches",
                 "pu_sample 1.0.0: pu_sample 1.1.0 is downloaded and will be installed when the map changes"):
        s.check(text in admin, f"the console of the admin has: {text}")
    s.printed("pu_sample: [2/2] pu_sample.txt, 23 bytes, SHA-256 matches")
    s.started("pu_sample", "1.0.0 old", "1.1.0 new")


@scenario
def respects_settings_changed_after_the_download(s):
    s.config(pu_auto_install=1)
    for name in ("pu_switched_off", "pu_cancelled"):
        s.sample(name)
        s.release(name, "1.1.0")
    s.run(f"wait {START}", LIST, "server amx_plugin_updater rollback pu_cancelled", "server pu_auto_install 0", MAP, f"wait {START}",
          "server pu_auto_install 0")  # the config has turned it on again
    s.printed("pu_switched_off 1.1.0 is downloaded and will be installed when the map changes")
    s.printed("pu_cancelled: the update to 1.1.0 is cancelled")
    for name in ("pu_switched_off", "pu_cancelled"):
        s.is_installed(name, "1.0.0", "old")

    # The files are still here, but nothing promises to install them until somebody asks for it
    s.config(pu_auto_install=0)
    s.console = ""
    s.run(f"wait {START}", LIST, MAP, f"wait {START}")
    s.printed("pu_switched_off 1.0.0: pu_switched_off 1.1.0 is available")
    s.check("is downloaded" not in s.console, "an update that will not be installed is not announced as downloaded")
    s.is_installed("pu_switched_off", "1.0.0", "old")
    s.run(f"wait {START}", "server amx_plugin_updater install PU_Switched_Off", "wait 3", LIST, MAP, f"wait {START}")
    s.printed("pu_switched_off 1.1.0 is downloaded and will be installed when the map changes")
    s.logged("pu_switched_off: 1.0.0 is replaced with 1.1.0, requested by the server console")
    s.is_installed("pu_switched_off", "1.1.0", "new")


@scenario
def keeps_a_newer_version(s):
    s.config(pu_auto_install=1)
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.run(f"wait {START}", "server pu_auto_install 0")
    s.check(s.state("pu_sample")["stage"] == "downloaded", "the update waits")
    s.sample("pu_sample", "2.0.0", "by hand")
    s.console = ""
    s.run(f"wait {START}", LIST, MAP, f"wait {START}")
    s.printed("pu_sample 2.0.0: the latest version is installed")
    s.is_installed("pu_sample", "2.0.0", "by hand")


@scenario
def continues_an_interrupted_download(s):
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.release("pu_sample", "2.0.0")
    s.config(pu_check_interval=0)
    (s.game / "test_url.txt").write_text(f"{s.http}/slow/{s.name}")
    s.run(f"wait {START}", f"{INSTALL} pu_sample", MAP, "wait 10", f"{INSTALL} pu_sample 2.0.0", MAP_BACK, "wait 10", MAP, f"wait {START}")
    s.logged("it will be repeated on the next one: pu_sample")
    s.started("pu_sample", "1.0.0 old", "1.0.0 old", "1.1.0 new", "2.0.0 new")
    s.logged("pu_sample: 1.0.0 is replaced with 1.1.0, requested by the server console")
    s.logged("pu_sample: 1.1.0 is replaced with 2.0.0, requested by the server console")
    s.check("interrupted" not in s.state(), "it is repeated only once")


@scenario
def retries_after_a_network_failure(s):
    s.sample("pu_sample")
    (s.game / "test_url.txt").write_text("http://127.0.0.1:9/closed")
    s.run(f"wait {START}", CHECK, "wait 5")
    s.logged("pu_sample: download failed:")
    s.printed("Not everything could be downloaded, see the AMX Mod X log")
    left = s.state()["last_check"] + 24 * 3600 - time.time()
    s.check(3400 < left < 3700, f"the next check is in an hour, not in {left:.0f} seconds")


@scenario
def waits_for_the_map_with_the_plugin(s):
    s.sample("pu_sample")
    s.plugins.remove("pu_sample")
    (s.amxx / "configs/maps").mkdir(exist_ok=True)
    (s.amxx / "configs/maps/plugins-de_dust2.ini").write_text("pu_sample.amxx debug\n")
    s.release("pu_sample", "1.1.0", files=("amxx",))
    s.config(pu_auto_install=1)
    s.run(f"wait {START}", MAP, f"wait {START}", MAP_BACK, f"wait {START}")
    s.started("pu_sample", "1.0.0 old", "1.1.0 old")
    s.logged("pu_sample: 1.1.0 has started")
    s.not_logged("rejected")
    s.is_installed("pu_sample", "1.1.0", "old")


@scenario
def updates_itself_only_by_command(s):
    source = (ROOT / "addons/amxmodx/scripting/plugin_updater.sma").read_text("utf-8")
    version = re.search(r'^new const PLUGIN_VERSION\[\] = "([^"+]+)', source, re.M)[1]
    following = version.rpartition(".")[0] + ".999"
    build = s.args.tests / "plugin_updater_local_next.amxx"
    lang = ROOT / "addons/amxmodx/data/lang/plugin_updater.txt"
    s.release("plugin_updater", following, build, files=("amxx",))
    s.config(pu_auto_install=1)
    s.run(f"wait {START}", "server echo NOT YET", MAP, f"wait {START}", "server amx_plugin_updater install plugin_updater", "wait 3", MAP_BACK, f"wait {START}", LIST)
    s.check(s.log().count("is downloaded") == 1, "the automatic check does not install it")
    # A development build has a longer version than the source
    s.check(re.search(rf"plugin_updater: {version}\S* is replaced with {following}, requested by the server console", s.log()), "the command installs it")
    s.check(re.search(rf"plugin_updater: {following} has started, {version}\S* is kept for a rollback", s.log()), "the new version confirms itself")
    s.printed(f"plugin_updater {following}: the latest version is installed")
    s.check((s.amxx / "plugins/plugin_updater.amxx").read_bytes() == build.read_bytes(), "the new file is in place")
    s.check(s.lang("plugin_updater").read_bytes() == lang.read_bytes(), "the language file is untouched")


@scenario
def works_for_an_admin_in_any_state(s):
    states = {"t": (1, 1), "ct": (2, 1), "spectator": (3, 0), "dead": (2, 0), "none": (0, 0)}
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    s.run(f"wait {START}", *(f"player {state} amx_plugin_updater rollback used_by_{state}" for state in states), "wait 4")
    for state, (team, alive) in states.items():
        s.logged(f"TEST {state}: team {team}, alive {alive}")
        s.check(f"used_by_{state}: there is no such plugin" in s.text("admin_console.log"), f"{state} can use the command")
    s.check(s.text("chat.log").count("pu_sample 1.1.0 is available") == len(states), "everyone gets the message")


@scenario
def tells_only_admins_on_a_full_server(s):
    s.sample("pu_sample")
    s.release("pu_sample", "1.1.0")
    # The admin leaves before the message is due. First a player without access takes the slot, then another admin
    s.run(f"wait {START}", "bot l say hello", "server kick Bot", "bot z say hello", "wait 4",
          "server kick Bot", "bot l say hello", "server kick Bot", "bot l say hello", "wait 4",
          "fill 30", "bot l amx_plugin_updater list", "wait 4")
    s.check(s.log().count("TEST Bot is in slot 1\n") == 4, "the new players take the same slot")
    s.logged("TEST Bot is in slot 32")
    messages = s.text("chat.log").count("pu_sample 1.1.0 is available")
    s.check(messages == 2, f"the admins in the first and in the last slot get one message each, not {messages} in total")
    s.check("pu_sample 1.0.0: pu_sample 1.1.0 is available" in s.text("admin_console.log"), "the admin in the last slot can use the command")


@scenario
def settings_together(s):
    check_settings(s, "decisions")


@scenario
def settings_for_the_updater_itself(s):
    check_settings(s, "itself")


@scenario
def settings_in_messages(s):
    check_settings(s, "messages")


def check_settings(s, part):
    """The combinations are in plugin_updater_settings.sma, which replaces the updater and stops the server itself."""
    (s.game / "settings_part.txt").write_text(part)
    s.install("plugin_updater", s.args.tests / "plugin_updater_settings.amxx")
    s.sample("pu_sample")
    s.run("wait 300", limit=300)
    lines = s.text("settings.txt").splitlines()
    for line in lines:
        s.check(not line.startswith("FAIL"), line)
    s.check("DONE" in lines, "all combinations are checked")


@scenario
def release_file_talks_to_github(s):
    """The only test that uses the network: the real file, the real address and the certificate check."""
    s.install("plugin_updater", s.args.plugins / "plugin_updater.amxx")
    s.sample("pu_sample")
    s.run(f"wait {START}", CHECK, "wait 15", LIST, "wait 1")
    s.logged("pu_sample: the latest release has no manifest.json")
    s.not_logged("download failed")
    s.printed("pu_sample 1.0.0: no information about releases")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", type=Path, default=ROOT / "build/server", help="server with Metamod, AMX Mod X and AmxxEasyHttp")
    parser.add_argument("--plugins", type=Path, default=ROOT / "build/plugins")
    parser.add_argument("--tests", type=Path, default=ROOT / "build/tests")
    parser.add_argument("--work", type=Path, default=ROOT / "build", help="where to put the copies of the server")
    parser.add_argument("--port", type=int, default=27200)
    parser.add_argument("--jobs", type=int, default=min(os.cpu_count() or 2, 8))
    parser.add_argument("names", nargs="*", help="scenarios to run, all by default")
    args = parser.parse_args()
    args.server, args.plugins, args.tests, args.work = (p.resolve() for p in (args.server, args.plugins, args.tests, args.work))

    (args.work / "web").mkdir(parents=True, exist_ok=True)
    web = ThreadingHTTPServer(("127.0.0.1", 0), lambda *a: Handler(*a, directory=str(args.work / "web")))
    threading.Thread(target=web.serve_forever, daemon=True).start()
    http = f"http://127.0.0.1:{web.server_address[1]}"

    def run(item):
        index, function = item
        server = Server(function.__name__, args, args.port + index, http)
        try:
            function(server)
            server.finish()
        except Exception as error:
            server.errors.append(f"{type(error).__name__}: {error}")
        return function.__name__, server

    chosen = [f for f in SCENARIOS if not args.names or f.__name__ in args.names]
    failed = 0
    with ThreadPoolExecutor(args.jobs) as pool:
        for future in as_completed([pool.submit(run, item) for item in enumerate(chosen)]):
            name, server = future.result()
            print("FAIL" if server.errors else "PASS", name, flush=True)
            for error in server.errors:
                print("    expected:", error)
            if server.errors:
                failed += 1
                print("    files:", server.path)
                print("    last run:", server.last_run.replace("\n", "\n        "), flush=True)
    print(f"{len(chosen) - failed} of {len(chosen)} passed")
    sys.exit(bool(failed or not chosen))


if __name__ == "__main__":
    main()
