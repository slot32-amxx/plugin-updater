# Game modes

Where the updater has to work and how it is checked. "Bots" means the scenarios in `run_scenarios.py`, which run in every pull request on Linux and Windows with AMX Mod X 1.9 and 1.10.

The updater does not touch the game: it replaces files between two maps and talks to admins. So the question for every mode is whether updates are still installed there and whether an admin can use the command and gets the messages.

| Mode or state | Has to work | What happens | Checked by |
| --- | --- | --- | --- |
| Bomb, `de_` | Yes | An update is installed when the map ends, the command works | Bots, `de_dust2`, `de_dust` |
| Hostages, `cs_` | Yes | The same | Bots, `cs_office` |
| VIP, `as_` | Yes | The same | Bots, `as_oilrig` |
| Map without a goal | Yes | The same | Bots, `boot_camp` |
| Terrorist, Counter-Terrorist | Yes | The command works. The message has the color of the team | Bots, colors in the game |
| Spectator, player without a team | Yes | The command works, admins often watch the game | Bots, the message in the game |
| Dead player | Yes | The command works | Bots, the message in the game |
| Start of a round, between rounds | Not relevant | Nothing depends on the round, files are replaced only when the map ends | |
| `sv_restart` | Yes | A downloaded update stays and is installed when the map ends | Bots |
| Change of the team | Not relevant | Nothing is stored for a team | |
| New player in the slot of another one | Yes | A player does not get the message meant for the admin who has left, another admin gets it once | Bots |
| Change of the map | Yes | Updates are installed, checked and, if they do not start, restored | Bots, five maps in a row |
| Crash or a killed server while a map is loading | Yes | The previous version is restored | Bots |
| Full server | Yes | An admin in the last slot gets the message and can use the command | Bots, 32 players |
| Empty server | Yes | Updates are checked, downloaded and installed | Bots |
| Bot, HLTV | Not relevant | They have no admin flags, so they get no messages | |
