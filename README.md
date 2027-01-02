# PluginUpdater

[![Download](https://img.shields.io/github/v/release/slot32-amxx/plugin-updater?label=download&color=ffb000)](https://github.com/slot32-amxx/plugin-updater/releases/latest)
[![AMX Mod X](https://img.shields.io/badge/AMX%20Mod%20X-1.9%20%7C%201.10-555)](#requirements)
[![Translations](https://img.shields.io/endpoint?url=https%3A%2F%2Fslot32-amxx.github.io%2Fpluginupdater%2Ftranslations.json)](addons/amxmodx/data/lang/plugin_updater.txt)
[![Build](https://github.com/slot32-amxx/plugin-updater/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/slot32-amxx/plugin-updater/actions/workflows/build.yml)
[![Downloads](https://img.shields.io/github/downloads/slot32-amxx/plugin-updater/total?label=downloads&color=555)](https://github.com/slot32-amxx/plugin-updater/releases)

AMX Mod X plugin for Counter-Strike 1.6 that checks for new versions of the [Slot32](https://slot32-amxx.github.io) plugins and installs them.

## Features

- Finds the installed Slot32 plugins and tells the admins about new versions
- By default it only reports, updates are installed by a command or by a setting
- Installs updates when the map changes, no server restart is needed
- Checks the size and SHA-256 of every downloaded file
- Keeps the previous version and restores it if the new one does not start
- Installs a major version only after an admin has confirmed it by its number

## Screenshots

The console of a server during a real update.

![The command "check" finds new versions of three plugins](.github/images/check.png)

![The command "install all" downloads them and checks the files](.github/images/install.png)

![After a map change the new versions work, the old ones are kept for a rollback](.github/images/installed.png)

## Requirements

A server on Linux or Windows with:

- [ReHLDS](https://github.com/rehlds/ReHLDS)
- [ReGameDLL_CS](https://github.com/rehlds/ReGameDLL_CS)
- [Metamod-r](https://github.com/rehlds/Metamod-R)
- [AMX Mod X](https://www.amxmodx.org/downloads-new.php) 1.9 or 1.10 with the `json` module, which is included
- [AmxxEasyHttp](https://github.com/Next21Team/AmxxEasyHttp/releases) 1.5.0, a module for downloads over HTTPS. Some hosting providers do not allow third-party modules

## Installation

1. Download the archive of AmxxEasyHttp for the system of your server and extract it into the `cstrike` directory. The file `data/amxx_easy_http_cacert.pem` from the archive is needed too: it is used to check HTTPS certificates.
2. Add this line to `addons/amxmodx/configs/modules.ini`:

    ```
    easy_http
    ```

    AMX Mod X can load the module without it too, but if other modules are listed there, the server sometimes crashes at the start.

3. Download `plugin_updater-<version>.zip` from the [releases page](https://github.com/slot32-amxx/plugin-updater/releases) and extract it into the `cstrike` directory.
4. Add this line to `addons/amxmodx/configs/plugins.ini`. Above the other Slot32 plugins it can also restore an update that crashes the server while a map is loading:

    ```
    plugin_updater.amxx
    ```

5. Restart the server.

When updating, replace both `plugin_updater.amxx` and `data/lang/plugin_updater.txt`, and read the [changelog](CHANGELOG.md). PluginUpdater can also replace them itself: use the command `amx_plugin_updater install plugin_updater` and change the map.

To try changes that are not released yet, take the [development build](https://github.com/slot32-amxx/plugin-updater/releases/tag/dev). It is for testing, not for a normal server.

## Commands

The command works in the console of the server and of the admins with a flag from `pu_access`.

| Command | Description |
| --- | --- |
| `amx_plugin_updater check` | Check for updates now |
| `amx_plugin_updater list` | Show the plugins, their versions and updates |
| `amx_plugin_updater install <name or all>` | Download an update and install it when the map changes. Major versions are left out |
| `amx_plugin_updater install <name> <version>` | The same for exactly this version. Only the newest regular or the newest major one can be named, not an older one. This is how a major version is confirmed |
| `amx_plugin_updater rollback <name>` | Cancel a downloaded update or restore the previous version from the next map. Refused for the plugins in `pu_exclude` |

The name is the name of the file without `.amxx`, for example `resetscore`.

The progress is shown in the console of the server and of the admin who used the command:

```
resetscore: 1.2.0 is available, installed 1.1.0
resetscore: downloading 1.2.0
resetscore: [1/2] resetscore.amxx, 10658 bytes, SHA-256 matches
resetscore: [2/2] resetscore.txt, 12904 bytes, SHA-256 matches
resetscore: 1.2.0 is downloaded and will be installed at the end of the map, requested by the server console
```

### Major versions

A version with a new first number, for example 2.0.0 after 1.2.0, may have other settings or requirements. It is never installed without a confirmation, neither by `pu_auto_install` nor by `install all`. The list shows where to read about the changes and which command installs it:

```
resetscore 1.2.0: resetscore 2.0.0 is available, a major version. Console command: amx_plugin_updater
  https://github.com/slot32-amxx/resetscore/releases
  Settings or requirements may have changed. To install it:
  amx_plugin_updater install resetscore 2.0.0
```

- If there is a regular update too, for example 1.3.0, it goes first: the chat offers only 1.3.0, unless you have rolled it back, and `install resetscore` installs it. The list shows both.
- If a newer version appears after you have read about 2.0.0, the command with the old number installs nothing and the list shows the new one.
- A confirmed version that waits for the end of the map is not replaced with a regular one, unless you name the number of that one. `rollback` cancels it.
- Configs are not changed. If the new version does not start, the previous one is restored as usual.

## Configuration

The plugin creates `addons/amxmodx/configs/plugins/plugin_updater.cfg` on the first start. Changes take effect after a map change.

| Cvar | Default | Description |
| --- | --- | --- |
| `pu_check_interval` | `24` | Hours between two checks for updates, `0` to check only by the command |
| `pu_auto_install` | `0` | Install updates without asking: `1` to install, `0` to only report them |
| `pu_exclude` | empty | Plugins to leave alone, separated by spaces |
| `pu_access` | `l` | Flags of the admins who see the messages and may use the command. Empty or `0` for the server console only |
| `pu_tag` | `PluginUpdater` | Tag before the messages, up to 31 bytes. The brackets are added by the plugin. Empty for no tag. Not used if all Slot32 plugins on the server have one tag, see below |

An existing config is never overwritten. To get cvars added by a newer version, delete the file or add them by hand.

### How the settings work together

- `pu_exclude` wins over everything else: the plugin is not checked, downloaded or installed, not even by its name. This is also true if the update was downloaded before. `rollback` is refused too: to restore the previous version, remove the plugin from the setting first.
- An update that was requested by the `install` command is installed whatever `pu_auto_install` is. An update that was downloaded automatically is installed only if `pu_auto_install` is still `1` when the map changes, or if somebody has used the `install` command since then.
- An update that was requested by the `install` command and waits for the end of the map is not replaced with a newer one by the automatic check or by `check`. The newer one follows with a later check, or replaces the first one if you use `install` again.
- With `pu_auto_install 1` the `check` command downloads the updates too, like the automatic check.
- With `pu_check_interval 0` nothing is checked, downloaded or installed until somebody uses the command, even with `pu_auto_install 1`.
- If there was no connection, the next automatic check is in an hour. `install <name>` does not move the next automatic check.
- `pu_access` does not change what is checked and installed, only who is told about it and may use the command.

### What it changes on the server

- Only `plugins/<name>.amxx` and `data/lang/<name>.txt` of the plugin that is updated. Configs are never touched. Your own changes in a language file are replaced, both by an update and by a rollback, the replaced file stays in the backup. Keep your own texts in `<name>_custom.txt`, this file is never touched, see [Translations](#translations).
- A version with a new first number is installed only by its name and number, see [Major versions](#major-versions).
- A version that did not start or was rolled back is not installed again, unless you name it in the `install` command.
- `rollback` restores the version that the last update has replaced. If you have replaced the plugin by hand since then, it does nothing.
- A `.amxx` file that you have replaced by hand is left alone: an update that was waiting for the end of the map is cancelled, and nothing is restored over your file. From the next map the plugin is updated as usual.
- PluginUpdater installs its own updates only by the command. If its new version does not start, copy the old files back by hand.
- Backups of the previous versions and the state are in `addons/amxmodx/data/plugin_updater`.

Files are downloaded only from [github.com/slot32-amxx](https://github.com/slot32-amxx), the address cannot be changed. No information about the server is collected.

Important events are written to the usual log of AMX Mod X. To see more details while looking for a mistake, add the word `debug` after `plugin_updater.amxx` in `plugins.ini`.

## Shared settings

What all Slot32 plugins on the server have in common is set up once, in `addons/amxmodx/configs/slot32.ini`. The settings are [described on the website](https://slot32-amxx.github.io/settings/).

For example, `chat_tag` sets one tag in the chat for all plugins, and `console_ad = 0` turns off the line with a link to the project in the console of the players.

## Translations

All messages are in `addons/amxmodx/data/lang/plugin_updater.txt`. Corrections and new languages are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md#translations).

To change a text or add a language only on your server, write it to the new file `plugin_updater_custom.txt` next to it. An update replaces `plugin_updater.txt`, but never your file. The format is [described on the website](https://slot32-amxx.github.io/settings/).

## Building

Builds, tests and releases are automated, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE), Copyright (c) 2026 Roman Kelesidis ([belomaxorka](https://github.com/belomaxorka))
