# Changelog

Versions follow [semantic versioning](https://semver.org).

## 1.2.0 - 2027-01-02

### Upgrading

- PluginUpdater installs its own updates only by the command `amx_plugin_updater install plugin_updater`, then change the map.

### Added

- Texts and languages of your own in `data/lang/plugin_updater_custom.txt`. They are used instead of the official ones, and updates do not touch the file. See [Own texts and languages](https://slot32-amxx.github.io/settings/).

## 1.1.0 - 2027-01-02

### Upgrading

- PluginUpdater installs its own updates only by the command `amx_plugin_updater install plugin_updater`, then change the map.
- When updating by hand, replace both `plugin_updater.amxx` and `data/lang/plugin_updater.txt`: the old language file does not have the new text.

### Added

- A major version, for example 2.0.0 after 1.2.0, can be installed by the command after a warning: `amx_plugin_updater install <name> <version>`. Without the number it is only reported, whatever `pu_auto_install` is.

### Changed

- `install all` says which major versions it leaves out, and `list` shows the command that installs them.
- Clearer texts in German, Dutch, Swedish, Finnish, Polish, Lithuanian, Macedonian, Romanian, Hungarian and Chinese. Finnish uses the polite form, Polish addresses nobody directly.

### Fixed

- A regular update is no longer hidden by a major one. With 1.1.0 and 2.0.0 released, a server with 1.0.0 gets 1.1.0 first. The same is true for a fix of an old version that is released after a major one.
- A plugin that was replaced by hand is left alone, even if the server has not loaded the new file yet. Before, an update at the end of the map, a `rollback` or a restart after an update could replace it with an older version and delete it.
- A language file with your own changes is no longer deleted when the previous version is restored, it stays in the backup.
- An update that was requested by the command and waits for the end of the map is no longer replaced by the automatic check with a newer one. Before, neither was installed if the download of the newer one failed.
- After an interrupted installation `list` shows the restored version, not the one that works until the next map.
- A long `pu_tag` is no longer cut in the middle of a letter.
- A setting on the first line of `configs/slot32.ini` works when Notepad has saved the file as UTF-8 with BOM.

## 1.0.1 - 2026-12-24

### Upgrading

- PluginUpdater installs its own updates only by the command `amx_plugin_updater install plugin_updater`, then change the map.

### Fixed

- `amx_plugin_updater install` also installs an update that was downloaded automatically before `pu_auto_install` was turned off. Before, it was announced on every map, but never installed.
- A downloaded update no longer replaces a newer version that was installed by hand.
- After a rollback `list` shows the version that will work from the next map, and the update can be installed again without waiting for that map.
- An installation that was started by the command goes on if the map changes during the download.
- `install all` says which versions it leaves out because they did not start or were rolled back.
- Capital letters in `pu_exclude` and in the names after the commands do not matter.
- Long lines are no longer cut in the console of an admin.

## 1.0.0 - 2026-12-24

First release.

### Added

- Checks the releases of the installed Slot32 plugins, by an interval and by the command `amx_plugin_updater check`.
- Tells the admins about new versions in the chat, `amx_plugin_updater list` shows all plugins and their versions.
- Installs updates when the map changes: by the command `amx_plugin_updater install`, or without asking with `pu_auto_install 1`.
- Shows the progress of downloads in the console of the server and of the admin who used the command.
- Checks the size and SHA-256 of every file before it is installed.
- Restores the previous version if the new one does not start, and by the command `amx_plugin_updater rollback`.
