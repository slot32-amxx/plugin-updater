# Changelog

Versions follow [semantic versioning](https://semver.org).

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
