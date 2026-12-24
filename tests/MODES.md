# Game modes

Where the updater has to work and how it is checked. "Bots" means the scenarios in `run_scenarios.py`, which run in every pull request on Linux and Windows with AMX Mod X 1.9 and 1.10.

| Mode or state | Has to work | What happens | Checked by |
| --- | --- | --- | --- |
| Bomb, hostages, VIP, map without a goal, rounds, `sv_restart`, change of the team | Not relevant | The updater does not touch the game: it replaces files between two maps and talks to admins | |
| Change of the map | Yes | Updates are installed, checked and, if they do not start, restored. A download that was started by the command and interrupted is repeated | Bots |
| Crash or a killed server while a map is loading | Yes | The previous version is restored | Bots |
| Admin who is a Terrorist, Counter-Terrorist, spectator, dead or without a team | Yes | The command works, the message has the color of the team | Bots, colors in the game |
| New player in the slot of another one | Yes | A player does not get the message meant for the admin who has left, another admin gets it once | Bots |
| Full server | Yes | An admin in the last slot gets the message and can use the command | Bots, 32 players |
| Empty server | Yes | Updates are checked, downloaded and installed | Bots |
| Bots, HLTV | Not relevant | They have no admin flags, so they get no messages | |
