// Copyright (c) 2026 Roman Kelesidis (belomaxorka)
// Released under the MIT License
//
// Shared code of the Slot32 plugins. It is compiled into every plugin:
// nothing has to be installed on the server for it.
//
// Requires AMX Mod X 1.9 or newer.

#if defined _slot32_included
	#endinput
#endif
#define _slot32_included

#include <amxmodx>

/**
 * Version of this file: major * 10000 + minor * 100 + patch.
 *
 * A plugin states the oldest version it can be built with:
 *
 *     #if S32_VERSION < 10000
 *         #error This plugin needs slot32.inc 1.0.0 or newer
 *     #endif
 */
#define S32_VERSION 10000

/** Size of the message tag, with the terminating zero. */
#define S32_TAG_SIZE 32

stock g_szS32Tag[S32_TAG_SIZE];

/**
 * Creates the cvar with the tag that s32_print() puts before the messages.
 * Call it in plugin_init(), before AutoExecConfig().
 *
 * @param szCvar        Name of the cvar, "<prefix>_tag"
 * @param szDefault     Default tag, usually the name of the plugin
 */
stock s32_create_tag_cvar(const szCvar[], const szDefault[])
{
	bind_pcvar_string(create_cvar(szCvar, szDefault, _, "Tag before the messages, without the brackets, empty for no tag"), g_szS32Tag, charsmax(g_szS32Tag));
}

/**
 * Prints a chat message in the common style: [Tag] message.
 * The brackets have the default color, the tag is green, the message has the color of the reader's team.
 *
 * @param id            Player index, 0 for everyone. Each player reads the message in their own language
 * @param szFormat      Format string, "%l" for the language keys
 * @param ...           Format parameters
 */
stock s32_print(const id, const szFormat[], any:...)
{
	new szMessage[192];
	new iFirst = id ? id : 1;
	new iLast = id ? id : MaxClients;

	for (new iPlayer = iFirst; iPlayer <= iLast; iPlayer++)
	{
		if (!is_user_connected(iPlayer) || is_user_bot(iPlayer))
		{
			continue;
		}

		SetGlobalTransTarget(iPlayer);
		vformat(szMessage, charsmax(szMessage), szFormat, 3);

		if (g_szS32Tag[0])
		{
			client_print_color(iPlayer, print_team_default, "^1[^4%s^1] ^3%s", g_szS32Tag, szMessage);
		}
		else
		{
			client_print_color(iPlayer, print_team_default, "^3%s", szMessage);
		}
	}
}

// Plugins built with different versions of this file share the settings file, the log and the localinfo key.
// Never change the names of the files, of the settings or of the key.

#define S32_AD_TEXT "[Slot32] Plugins for Counter-Strike 1.6 servers: https://slot32-amxx.github.io"
#define S32_AD_LOCALINFO "_s32_ad_time"

// Tests make the minute shorter
#if !defined S32_AD_MINUTE
	#define S32_AD_MINUTE 60.0
#endif

enum S32LogMode
{
	S32Log_Off = 0,
	S32Log_Normal,
	S32Log_Debug
};

stock bool:g_bS32SettingsRead;
stock bool:g_bS32Ad = true;
stock Float:g_flS32AdInterval = 5.0;
stock S32LogMode:g_iS32LogMode = S32Log_Normal;
stock bool:g_bS32LogFile = true;
stock bool:g_bS32LogConsole = true;

/**
 * Writes an important event to the common log of the Slot32 plugins: what an admin did, what went wrong.
 * The name of the plugin is added by itself. Write in English, without line breaks, IP addresses and passwords.
 *
 * Server owners choose in configs/slot32.ini whether the log is on and where it goes:
 * logs/slot32_<date>.log, the server console or both.
 *
 * @param szFormat      Format string
 * @param ...           Format parameters
 */
stock s32_log(const szFormat[], any:...)
{
	new szMessage[256];
	vformat(szMessage, charsmax(szMessage), szFormat, 2);
	s32_write_log(S32Log_Normal, szMessage);
}

/**
 * Writes details that help to find a mistake. They are in the log only with log = 2.
 *
 * @param szFormat      Format string
 * @param ...           Format parameters
 */
stock s32_log_debug(const szFormat[], any:...)
{
	new szMessage[256];
	vformat(szMessage, charsmax(szMessage), szFormat, 2);
	s32_write_log(S32Log_Debug, szMessage);
}

// log_to_file() is not used: it always writes to the server console as well
stock s32_write_log(const S32LogMode:iMode, const szMessage[])
{
	s32_read_settings();

	if (iMode > g_iS32LogMode)
	{
		return;
	}

	new szPlugin[32], szTime[32], szLine[384];
	get_plugin(-1, .name = szPlugin, .len2 = charsmax(szPlugin));
	get_time("%Y-%m-%d %H:%M:%S", szTime, charsmax(szTime));
	formatex(szLine, charsmax(szLine), "%s [%s]%s %s", szTime, szPlugin, iMode == S32Log_Debug ? " debug:" : "", szMessage);

	if (g_bS32LogConsole)
	{
		server_print("%s", szLine);
	}

	if (g_bS32LogFile)
	{
		new szPath[PLATFORM_MAX_PATH], szName[32];
		get_localinfo("amxx_logs", szPath, charsmax(szPath));
		get_time("/slot32_%Y%m%d.log", szName, charsmax(szName));
		add(szPath, charsmax(szPath), szName);
		write_file(szPath, szLine);
	}
}

/**
 * Starts the console message with a link to the project. Call it once in plugin_init().
 * All plugins of the line on a server share one message, whichever timer fires first prints it.
 * Server owners change it in configs/slot32.ini.
 */
stock s32_start_ad()
{
	// The game time starts from zero on every map
	set_localinfo(S32_AD_LOCALINFO, "");
	s32_read_settings();

	if (g_bS32Ad)
	{
		set_task(g_flS32AdInterval, "s32_ad_task", .flags = "b");
	}
}

public s32_ad_task()
{
	new szTime[16];
	new Float:flNow = get_gametime();

	get_localinfo(S32_AD_LOCALINFO, szTime, charsmax(szTime));

	// Another plugin has just printed it. The timers may differ by a few frames
	if (szTime[0] && flNow - str_to_float(szTime) < g_flS32AdInterval * 0.9)
	{
		return;
	}

	float_to_str(flNow, szTime, charsmax(szTime));
	set_localinfo(S32_AD_LOCALINFO, szTime);

	for (new id = 1; id <= MaxClients; id++)
	{
		if (is_user_connected(id) && !is_user_bot(id))
		{
			client_print(id, print_console, "%s", S32_AD_TEXT);
		}
	}

#if defined S32_ON_AD
	S32_ON_AD();
#endif
}

// These settings are not cvars: a cvar gets into the generated config of the plugin that happens to be loaded first
stock s32_read_settings()
{
	if (g_bS32SettingsRead)
	{
		return;
	}

	g_bS32SettingsRead = true;

	new szPath[PLATFORM_MAX_PATH], szLine[128], szKey[32], szValue[16];
	get_localinfo("amxx_configsdir", szPath, charsmax(szPath));
	add(szPath, charsmax(szPath), "/slot32.ini");

	new Float:flMinutes = 5.0;

	if (!file_exists(szPath))
	{
		s32_create_settings(szPath);
	}

	new iFile = fopen(szPath, "rt");

	while (iFile && fgets(iFile, szLine, charsmax(szLine)))
	{
		trim(szLine);

		if (!szLine[0] || szLine[0] == ';')
		{
			continue;
		}

		strtok2(szLine, szKey, charsmax(szKey), szValue, charsmax(szValue), '=', TRIM_FULL);

		if (equal(szKey, "console_ad"))
		{
			g_bS32Ad = str_to_num(szValue) != 0;
		}
		else if (equal(szKey, "console_ad_interval"))
		{
			flMinutes = str_to_float(szValue);
		}
		else if (equal(szKey, "log"))
		{
			g_iS32LogMode = S32LogMode:clamp(str_to_num(szValue), _:S32Log_Off, _:S32Log_Debug);
		}
		else if (equal(szKey, "log_file"))
		{
			g_bS32LogFile = str_to_num(szValue) != 0;
		}
		else if (equal(szKey, "log_console"))
		{
			g_bS32LogConsole = str_to_num(szValue) != 0;
		}
	}

	if (iFile)
	{
		fclose(iFile);
	}

	g_flS32AdInterval = floatmax(flMinutes, 1.0) * S32_AD_MINUTE;
}

stock s32_create_settings(const szPath[])
{
	new iFile = fopen(szPath, "wt");

	if (!iFile)
	{
		return;
	}

	fputs(iFile, "; Settings shared by all Slot32 plugins. Changes take effect after a map change.^n^n");
	fputs(iFile, "; What the plugins write to the log: 0 nothing, 1 important events, 2 also details for finding mistakes^n");
	fputs(iFile, "log = 1^n^n");
	fputs(iFile, "; Write the log to addons/amxmodx/logs/slot32_<date>.log^n");
	fputs(iFile, "log_file = 1^n^n");
	fputs(iFile, "; Write the log to the server console^n");
	fputs(iFile, "log_console = 1^n^n");
	fputs(iFile, "; Message with a link to the project in the console of the players: 1 to show, 0 to turn off^n");
	fputs(iFile, "console_ad = 1^n^n");
	fputs(iFile, "; Minutes between the messages, at least 1^n");
	fputs(iFile, "console_ad_interval = 5^n");
	fclose(iFile);
}
