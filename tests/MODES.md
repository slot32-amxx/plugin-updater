# Game modes

Where the updater has to work and how it is checked. "Bots" means the scenarios in `run_scenarios.py`, which run in every pull request on Linux and Windows with AMX Mod X 1.9 and 1.10.

| Mode or state | Has to work | What happens | Checked by |
| --- | --- | --- | --- |
| Bomb, hostages, VIP, map without a goal, rounds, `sv_restart`, change of the team | Not relevant | The updater does not touch the game: it replaces files between two maps and talks to admins | |
| Change of the map | Yes | Updates are installed, checked and, if they do not start, restored. A download that was started by the command and interrupted is repeated | Bots |
| Crash or a killed server while a map is loading | Yes | The previous version is restored | Bots |
| Crash or a killed server between two files of an installation | Yes | The previous version is restored, whatever was replaced by then | Bots, every step |
| Files replaced by the owner: during the map, after an update, while the server is off, after a crash | Yes | The plugin of the owner stays. A language file that is replaced goes to the backup | Bots |
| Own texts of the server owner, `<name>_custom.txt` | Yes | No update, rollback or crash changes, copies or deletes them. A release that contains such a file is refused | Bots, in every scenario |
| Admin who is a Terrorist, Counter-Terrorist, spectator, dead or without a team | Yes | The command works, the message has the color of the team | Bots, colors in the game |
| New player in the slot of another one | Yes | A player does not get the message meant for the admin who has left, another admin gets it once | Bots |
| Full server | Yes | An admin in the last slot gets the message and can use the command | Bots, 32 players |
| Empty server | Yes | Updates are checked, downloaded and installed | Bots |
| Bots, HLTV | Not relevant | They have no admin flags, so they get no messages | |

## Settings together

Settings that take part in one decision are checked in every combination by `plugin_updater_settings.sma`, the scenarios `settings_together`, `settings_for_the_updater_itself` and `settings_in_messages`. The answers of GitHub and the commands are replaced there, so it needs neither a network nor a map change. Real downloads, map changes and what `rollback` refuses are in the other scenarios.

The state file and the config of PluginUpdater 1.0.1 are checked by `continues_after_an_older_updater`.

| Decision | Settings and states | What wins |
| --- | --- | --- |
| Who gets the messages and may use the command | `pu_access`, the flags of the admin | Any of the flags is enough. Empty or `0`: nobody but the console of the server. The checks go on either way |
| When the updater checks by itself | `pu_check_interval`, the time and the result of the last check, a check that is running | `0`: never. No connection: in an hour, but not later than usual. `install <name>` does not count as a check. If the clock was moved back, at once |
| What is downloaded | `pu_exclude`, `pu_auto_install`, who started the check, the number in the command, the regular and the major release, whether they are listed in `versions.json`, a rollback, a download or a confirmation before, the updater itself | Excluded: nothing. With a number: exactly that version, if it is the newest regular or major one. Without a number: only the newest version with the same first number, and it does not replace a confirmed major one. An update that was requested by the command and waits is replaced only by another command, not by the automatic check or `check`. `install <name>` takes it always, `install all` not after a rollback, the automatic check and `check` only with `pu_auto_install 1`, not after a rollback and never the updater itself. Without `versions.json` only the latest release is known |
| What is installed at the end of the map | `pu_exclude`, `pu_auto_install`, who wanted the update, the version that is installed by then, a plugin that was replaced by hand during the map | Excluded, replaced or not newer any more: nothing. Requested by the command: always. Downloaded automatically: only with `pu_auto_install 1`. The list promises exactly what will be installed |
| What `rollback` does | `pu_exclude`, an update that waits, the previous version, a plugin that was replaced by hand | Excluded: nothing. Cancels the update that waits, otherwise restores the previous version, but not over a plugin that was replaced by hand |
| Which message describes a plugin | `pu_exclude`, `pu_auto_install` and the state of the update | The first that applies: excluded, unknown format, will be installed, did not start, restored until the next map, no information, latest, new regular version, new major version. The admins are told without asking about an unknown format, an installation, a failure and a new version that nobody has rolled back. The list also shows how to install a major version, unless it is excluded, has an unknown format or is already confirmed. The chat mentions it next to a regular one only if it did not start or the regular one was rejected |

`pu_tag` takes part in none of these. Its order with `chat_tag` is tested in `slot32-inc`.
