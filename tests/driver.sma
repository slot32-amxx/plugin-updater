// Runs the commands from test_script.txt one after another. The position survives a map change
//   wait <seconds>             do nothing
//   server <command>           run a command in the server console
//   bot <flags> <command>      run a command on behalf of a new bot with these admin flags
//   player <state> <command>   the same for an admin who is a t, ct, spectator, dead or none (without a team)
//   fill <count>               connect bots without access
//   upload <plugin>            replace its files with the ones from the directory "upload", like an owner does it by FTP
//   delete <plugin>            delete its file
#include <amxmodx>
#include <fakemeta>
#include <reapi>

#pragma semicolon 1

new const SCRIPT[] = "test_script.txt";
new const POSITION[] = "_test_position";

public plugin_init()
{
	register_plugin("Test Driver", "1.0.0", "tests");
}

public OnConfigsExecuted()
{
	set_task(0.5, "RunNext");
}

public RunNext()
{
	new szPosition[8], szLine[192], szAction[16], szRest[192], iLength;

	get_localinfo(POSITION, szPosition, charsmax(szPosition));
	new iLine = str_to_num(szPosition);

	if (!read_file(SCRIPT, iLine, szLine, charsmax(szLine), iLength))
	{
		server_cmd("quit");
		return;
	}

	num_to_str(iLine + 1, szPosition, charsmax(szPosition));
	set_localinfo(POSITION, szPosition);
	strtok2(szLine, szAction, charsmax(szAction), szRest, charsmax(szRest), ' ', TRIM_FULL);

	new Float:flDelay = 0.5;

	if (equal(szAction, "wait"))
	{
		flDelay = str_to_float(szRest);
	}
	else if (equal(szAction, "bot"))
	{
		new szFlags[32];
		strtok2(szRest, szFlags, charsmax(szFlags), szRest, charsmax(szRest), ' ', TRIM_FULL);
		RunCommand(CreateBot("Bot", szFlags), szRest);
	}
	else if (equal(szAction, "player"))
	{
		new szState[16];
		strtok2(szRest, szState, charsmax(szState), szRest, charsmax(szRest), ' ', TRIM_FULL);
		new id = CreateBot(szState, "l");
		SetState(id, szState);
		log_amx("TEST %s: team %d, alive %d", szState, get_member(id, m_iTeam), is_user_alive(id));
		RunCommand(id, szRest);
	}
	else if (equal(szAction, "fill"))
	{
		for (new i, iCount = str_to_num(szRest); i < iCount; i++)
		{
			CreateBot(fmt("Player %d", i), "z");
		}
	}
	else if (equal(szAction, "upload"))
	{
		Upload(fmt("upload/%s.amxx", szRest), fmt("addons/amxmodx/plugins/%s.amxx", szRest));
		Upload(fmt("upload/%s.txt", szRest), fmt("addons/amxmodx/data/lang/%s.txt", szRest));
	}
	else if (equal(szAction, "delete"))
	{
		delete_file(fmt("addons/amxmodx/plugins/%s.amxx", szRest));
	}
	else
	{
		server_print("> %s", szRest);
		server_cmd("%s", szRest);
	}

	set_task(flDelay, "RunNext");
}

Upload(const szFrom[], const szTo[])
{
	if (file_exists(szFrom))
	{
		delete_file(szTo);
		log_amx("TEST upload of %s: %d", szTo, rename_file(szFrom, szTo, 1));
	}
}

CreateBot(const szName[], const szFlags[])
{
	new szReject[128];
	new id = engfunc(EngFunc_CreateFakeClient, szName);
	dllfunc(DLLFunc_ClientConnect, id, szName, "127.0.0.1", szReject);
	dllfunc(DLLFunc_ClientPutInServer, id);

	remove_user_flags(id);
	set_user_flags(id, read_flags(szFlags));
	log_amx("TEST %s is in slot %d", szName, id);
	return id;
}

SetState(const id, const szState[])
{
	if (equal(szState, "none"))
	{
		return;
	}

	if (equal(szState, "spectator"))
	{
		rg_join_team(id, TEAM_SPECTATOR);
		return;
	}

	rg_join_team(id, equal(szState, "t") ? TEAM_TERRORIST : TEAM_CT);
	rg_round_respawn(id);

	if (equal(szState, "dead"))
	{
		// The game ignores the kill until the menus of a new player are over
		set_member(id, m_iJoiningState, JOINED);
		user_kill(id);
	}
}

RunCommand(const id, const szText[])
{
	new szCommand[64], szFirst[64], szSecond[64], szRest[128];

	strtok2(szText, szCommand, charsmax(szCommand), szRest, charsmax(szRest), ' ', TRIM_FULL);
	strtok2(szRest, szFirst, charsmax(szFirst), szSecond, charsmax(szSecond), ' ', TRIM_FULL);
	amxclient_cmd(id, szCommand, szFirst, szSecond);
}
