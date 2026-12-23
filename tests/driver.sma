// Runs the commands from test_script.txt one after another. The position survives a map change
//   wait <seconds>             do nothing
//   server <command>           run a command in the server console
//   bot <flags or -> <command> run a command on behalf of a new bot with these admin flags
#include <amxmodx>
#include <fakemeta>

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
		RunByBot(szRest);
	}
	else
	{
		server_print("> %s", szRest);
		server_cmd("%s", szRest);
	}

	set_task(flDelay, "RunNext");
}

RunByBot(const szText[])
{
	new szFlags[32], szCommand[64], szArgs[128], szReject[128];

	strtok2(szText, szFlags, charsmax(szFlags), szArgs, charsmax(szArgs), ' ', TRIM_FULL);
	strtok2(szArgs, szCommand, charsmax(szCommand), szArgs, charsmax(szArgs), ' ', TRIM_FULL);

	new id = engfunc(EngFunc_CreateFakeClient, "Bot");
	dllfunc(DLLFunc_ClientConnect, id, "Bot", "127.0.0.1", szReject);
	dllfunc(DLLFunc_ClientPutInServer, id);

	remove_user_flags(id);
	set_user_flags(id, read_flags(szFlags));

	new szFirst[64], szSecond[64];
	strtok2(szArgs, szFirst, charsmax(szFirst), szSecond, charsmax(szSecond), ' ', TRIM_FULL);
	amxclient_cmd(id, szCommand, szFirst, szSecond);
}
