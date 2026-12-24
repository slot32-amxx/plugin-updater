# Changelog

Versions follow [semantic versioning](https://semver.org).

## 1.0.0 - 2026-12-24

First release.

### Added

- Checks the releases of the installed Slot32 plugins, by an interval and by the command `amx_plugin_updater check`.
- Tells the admins about new versions in the chat, `amx_plugin_updater list` shows all plugins and their versions.
- Installs updates when the map changes: by the command `amx_plugin_updater install`, or without asking with `pu_auto_install 1`.
- Shows the progress of downloads in the console of the server and of the admin who used the command.
- Checks the size and SHA-256 of every file before it is installed.
- Restores the previous version if the new one does not start, and by the command `amx_plugin_updater rollback`.
