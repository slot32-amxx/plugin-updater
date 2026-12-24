// PluginUpdater: checks for new versions of the Slot32 plugins and installs them
// https://slot32-amxx.github.io/pluginupdater/
//
// Copyright (c) 2026 Roman Kelesidis (belomaxorka)
// MIT License: https://github.com/slot32-amxx/plugin-updater/blob/main/LICENSE

#include <amxmodx>
#include <amxmisc>
#include <json>
#include <easy_http>
#include <slot32>

#pragma semicolon 1

#if S32_VERSION < 10000
	#error This plugin needs slot32.inc 1.0.0 or newer
#endif

new const PLUGIN_NAME[] = "PluginUpdater";
new const PLUGIN_VERSION[] = "1.0.1";
new const PLUGIN_AUTHOR[] = "belomaxorka";

// Only the tests change these: they use a local server and do not wait for minutes.
// There is no setting for the address on purpose, code must not come from anywhere else
#if !defined PU_BASE_URL
	#define PU_BASE_URL "https://github.com/slot32-amxx"
	#define PU_TIMER 60.0
	#define PU_GREETING_DELAY 15.0
#endif

#define NAME_SIZE 32
#define VERSION_SIZE 32
#define HASH_SIZE 65
#define CALLER_SIZE 128

const MANIFEST_SCHEMA = 1;
const RETRY_DELAY = 3600;
const HTTP_TIMEOUT = 30000;
const HTTP_OK = 200;
const HTTP_NOT_FOUND = 404;

new const COMMAND_USAGE[] = "<check | list | install <name or all> | rollback <name>>";

// What a release may contain, FILE_KEYS are the names in the state file
enum
{
	File_Plugin,
	File_Lang,
	File_Count
};

new const FILE_KEYS[File_Count][] = { "plugin", "lang" };
new const FILE_EXTENSIONS[File_Count][] = { "amxx", "txt" };
new const FILE_DIRS[File_Count][] = { "plugins", "data/lang" };

const REQUEST_MANIFEST = -1;

enum _:RequestData
{
	Request_Name[NAME_SIZE],
	Request_File
};

enum _:Release
{
	Release_Version[VERSION_SIZE],
	Release_Files,
	Release_Sizes[File_Count],
	Release_PluginHash[HASH_SIZE],
	Release_LangHash[HASH_SIZE]
};

// An update goes through these stages, they are written to the state file
new const STAGE_NONE[] = "";
new const STAGE_DOWNLOADED[] = "downloaded";
new const STAGE_INSTALLING[] = "installing";
new const STAGE_INSTALLED[] = "installed";

new const DIR_DOWNLOAD[] = "download";
new const DIR_BACKUP[] = "backup";

new g_iCheckInterval;
new bool:g_bAutoInstall;
new g_szExclude[256];
new g_szAccess[32];

new JSON:g_jState;
new Trie:g_tUpdated;
// Plugins whose previous version is back in place, but the other one is loaded until the map changes
new Trie:g_tRestored;
new bool:g_bReady;

// The check that is running now. The caller is a user id, 0 for the server console
new bool:g_bChecking;
new bool:g_bAutomatic;
new bool:g_bFailed;
new bool:g_bRetry;
new g_iRequests;
new g_iCaller;
new g_szCaller[CALLER_SIZE];
new g_szInstall[NAME_SIZE];

// Runs before plugin_init of the other plugins: if one of them crashes the server there, the next start knows it.
// Not in plugin_natives: get_localinfo there breaks the loading of the plugins below this one, AMX Mod X keeps
// a pointer to the plugins directory in the same static buffers of the engine
public plugin_precache()
{
	new szPath[PLATFORM_MAX_PATH];

	g_tUpdated = TrieCreate();
	g_tRestored = TrieCreate();

	GetStorePath("", szPath, charsmax(szPath));
	mkdir(szPath);
	GetStorePath(DIR_DOWNLOAD, szPath, charsmax(szPath));
	mkdir(szPath);
	GetStorePath(DIR_BACKUP, szPath, charsmax(szPath));
	mkdir(szPath);

	LoadState();
	RecoverUpdates();
}

public plugin_init()
{
	register_plugin(PLUGIN_NAME, PLUGIN_VERSION, PLUGIN_AUTHOR);
	register_dictionary("common.txt");
	register_dictionary("plugin_updater.txt");
	register_concmd("amx_plugin_updater", "CmdUpdater", -1, COMMAND_USAGE);

	s32_init("pu_tag", PLUGIN_NAME);
	bind_pcvar_num(create_cvar("pu_check_interval", "24", _, "Hours between two checks for updates, 0 to check only by the command", true, 0.0, true, 8760.0), g_iCheckInterval);
	bind_pcvar_num(create_cvar("pu_auto_install", "0", _, "Install updates without asking: 1 to install, 0 to only report them", true, 0.0, true, 1.0), g_bAutoInstall);
	bind_pcvar_string(create_cvar("pu_exclude", "", _, "Plugins to leave alone, separated by spaces, for example resetscore"), g_szExclude, charsmax(g_szExclude));
	bind_pcvar_string(create_cvar("pu_access", "l", _, "Flags of the admins who see the messages and may use the command, empty or 0 for the server console only"), g_szAccess, charsmax(g_szAccess));
	AutoExecConfig(true, "plugin_updater");
}

public OnConfigsExecuted()
{
	ConfirmUpdates();
	g_bReady = true;

	set_task(PU_TIMER, "OnTimer", .flags = "b");
	ResumeInstall();
}

// The files of a running plugin can be replaced: the server reads them only when a map starts
public plugin_end()
{
	InstallDownloaded();
	RememberInstall();
	WriteStateNumber("starting", 0);
	SaveState();
}

public client_putinserver(id)
{
	set_task(PU_GREETING_DELAY, "OnGreeting", id);
}

public client_disconnected(id)
{
	remove_task(id);
}

public OnGreeting(const id)
{
	if (is_user_connected(id) && HasAccess(id))
	{
		ReportToChat(id);
	}
}

public OnTimer()
{
	if (g_bChecking || g_iCheckInterval <= 0)
	{
		return;
	}

	new iPassed = get_systime() - ReadStateNumber("last_check");

	// A negative time means that the clock of the server was moved back
	if (iPassed < 0 || iPassed >= g_iCheckInterval * 3600)
	{
		g_bAutomatic = true;
		copy(g_szCaller, charsmax(g_szCaller), "the automatic check");
		StartCheck("");
	}
}

public CmdUpdater(const id)
{
	new szAction[16], szName[NAME_SIZE];

	if (!HasAccess(id))
	{
		Reply(id, "NO_ACC_COM");
		return PLUGIN_HANDLED;
	}

	read_argv(1, szAction, charsmax(szAction));
	read_argv(2, szName, charsmax(szName));
	strtolower(szName);

	if (equal(szAction, "list"))
	{
		PrintList(id);
	}
	else if (equal(szAction, "check"))
	{
		CheckByCommand(id, "");
	}
	else if (equal(szAction, "install") && szName[0])
	{
		if (!equal(szName, "all") && !IsKnownPlugin(id, szName))
		{
			return PLUGIN_HANDLED;
		}

		CheckByCommand(id, szName);
	}
	else if (equal(szAction, "rollback") && szName[0])
	{
		if (IsKnownPlugin(id, szName))
		{
			RollBack(id, szName);
		}
	}
	else
	{
		console_print(id, "amx_plugin_updater %s", COMMAND_USAGE);
	}

	return PLUGIN_HANDLED;
}

bool:HasAccess(const id)
{
	if (!id)
	{
		return true;
	}

	// read_flags() would take "0" for a real flag
	return g_szAccess[0] != '0' && (get_user_flags(id) & read_flags(g_szAccess));
}

bool:IsKnownPlugin(const id, const szName[])
{
	if (FindPlugin(szName) == -1)
	{
		Reply(id, "PU_NOT_FOUND", szName);
		return false;
	}

	if (IsExcluded(szName))
	{
		Reply(id, "PU_EXCLUDED");
		return false;
	}

	return true;
}

// ---- Checking and downloading

CheckByCommand(const id, const szInstall[])
{
	if (!g_bReady || g_bChecking)
	{
		Reply(id, "PU_BUSY");
		return;
	}

	Reply(id, "PU_CHECKING");

	g_bAutomatic = false;
	g_iCaller = id ? get_user_userid(id) : 0;
	DescribeCaller(id, g_szCaller, charsmax(g_szCaller));
	StartCheck(szInstall);
}

StartCheck(const szInstall[])
{
	new szName[NAME_SIZE], szVersion[VERSION_SIZE], szUrl[256];

	copy(g_szInstall, charsmax(g_szInstall), szInstall);
	g_bChecking = true;
	g_bFailed = false;

	if (g_szInstall[0])
	{
		log_amx("Looking for updates to install: %s, requested by %s", g_szInstall, g_szCaller);
		ShowToCaller(fmt("Looking for updates to install: %s", g_szInstall));
	}
	else
	{
		if (plugin_flags() & AMX_FLAG_DEBUG)
		{
			log_amx("Looking for updates, requested by %s", g_szCaller);
		}

		ShowToCaller("Looking for updates");
	}

	g_bRetry = false;

	// Keeps the check open until all requests are sent
	g_iRequests = 1;

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (!GetOwnPlugin(i, szName, szVersion) || IsExcluded(szName))
		{
			continue;
		}

		if (!IsWholeLine() && !equal(szName, g_szInstall))
		{
			continue;
		}

		GetRepositoryUrl(szName, szUrl, charsmax(szUrl));
		add(szUrl, charsmax(szUrl), "/releases/latest/download/manifest.json");
		SendRequest(szUrl, szName, REQUEST_MANIFEST);
	}

	CloseRequest();
}

// The module cancels the downloads when the map changes. A command of an admin must not get lost with them
RememberInstall()
{
	if (!g_bChecking || !g_szInstall[0])
	{
		return;
	}

	new szCaller[CALLER_SIZE];
	GetPrintableCaller(szCaller, charsmax(szCaller));

	json_object_set_string(g_jState, "interrupted.install", g_szInstall, true);
	json_object_set_string(g_jState, "interrupted.requested_by", szCaller, true);
	log_amx("The map has changed during the download, it will be repeated on the next one: %s", g_szInstall);
}

ResumeInstall()
{
	new szInstall[NAME_SIZE];
	json_object_get_string(g_jState, "interrupted.install", szInstall, charsmax(szInstall), true);

	if (!szInstall[0])
	{
		return;
	}

	json_object_get_string(g_jState, "interrupted.requested_by", g_szCaller, charsmax(g_szCaller), true);

	// Removed before the start: whatever happens now, it is not repeated forever
	json_object_remove(g_jState, "interrupted");
	SaveState();

	g_bAutomatic = false;
	g_iCaller = 0;
	StartCheck(szInstall);
}

bool:IsWholeLine()
{
	return !g_szInstall[0] || equal(g_szInstall, "all");
}

SendRequest(const szUrl[], const szName[], const iFile)
{
	new aRequest[RequestData];
	new EzHttpOptions:iOptions = ezhttp_create_options();

	copy(aRequest[Request_Name], charsmax(aRequest[Request_Name]), szName);
	aRequest[Request_File] = iFile;

	ezhttp_option_set_user_agent(iOptions, PLUGIN_NAME);
	ezhttp_option_set_connect_timeout(iOptions, HTTP_TIMEOUT);
	ezhttp_option_set_timeout(iOptions, HTTP_TIMEOUT);
	ezhttp_option_set_user_data(iOptions, aRequest, sizeof(aRequest));

	g_iRequests++;
	ezhttp_get(szUrl, "OnResponse", iOptions);
}

public OnResponse(const EzHttpRequest:iRequest)
{
	new aRequest[RequestData];
	ezhttp_get_user_data(iRequest, aRequest);

	new bool:bDone = (aRequest[Request_File] == REQUEST_MANIFEST)
		? OnManifest(iRequest, aRequest[Request_Name])
		: OnFile(iRequest, aRequest[Request_Name], aRequest[Request_File]);

	if (!bDone)
	{
		g_bFailed = true;
	}

	CloseRequest();
}

CloseRequest()
{
	if (--g_iRequests > 0)
	{
		return;
	}

	g_bChecking = false;

	if (IsWholeLine())
	{
		// After a network failure the next try is in an hour, not in a whole interval
		new iDelay = g_bRetry ? max(g_iCheckInterval * 3600 - RETRY_DELAY, 0) : 0;
		WriteStateNumber("last_check", get_systime() - iDelay);
	}

	SaveState();

	if (g_bAutomatic)
	{
		for (new id = 1; id <= MaxClients; id++)
		{
			if (is_user_connected(id) && HasAccess(id))
			{
				ReportToChat(id);
			}
		}

		return;
	}

	new id = FindCaller();

	if (g_iCaller && !id)
	{
		return;
	}

	if (g_bFailed)
	{
		Reply(id, "PU_FAILED");
	}

	PrintList(id);
}

bool:IsResponseGood(const EzHttpRequest:iRequest, const szName[])
{
	if (ezhttp_get_error_code(iRequest) != EZH_OK)
	{
		new szError[128];
		ezhttp_get_error_message(iRequest, szError, charsmax(szError));
		Report("%s: download failed: %s", szName, szError);
		g_bRetry = true;
		return false;
	}

	if (ezhttp_get_http_code(iRequest) != HTTP_OK)
	{
		Report("%s: download failed: HTTP %d", szName, ezhttp_get_http_code(iRequest));
		g_bRetry = true;
		return false;
	}

	return true;
}

bool:OnManifest(const EzHttpRequest:iRequest, const szName[])
{
	static szData[4096];
	new aRelease[Release], szCurrent[VERSION_SIZE];

	// Not an error: the plugin may have no releases for the updater yet
	if (ezhttp_get_error_code(iRequest) == EZH_OK && ezhttp_get_http_code(iRequest) == HTTP_NOT_FOUND)
	{
		ReportDetail("%s: the latest release has no manifest.json", szName);
		return true;
	}

	if (!IsResponseGood(iRequest, szName))
	{
		return false;
	}

	ezhttp_get_data(iRequest, szData, charsmax(szData));

	new JSON:jManifest = json_parse(szData);
	new bool:bValid = ReadManifest(jManifest, szName, aRelease);

	if (jManifest != Invalid_JSON)
	{
		json_free(jManifest);
	}

	if (!bValid || FindPlugin(szName, szCurrent) == -1)
	{
		return false;
	}

	WriteState(szName, "latest", aRelease[Release_Version]);

	if (CompareVersions(aRelease[Release_Version], szCurrent) <= 0)
	{
		return true;
	}

	Report("%s: %s is available, installed %s", szName, aRelease[Release_Version], szCurrent);

	if (ShouldDownload(szName, szCurrent, aRelease[Release_Version]))
	{
		StartDownload(szName, aRelease);
	}

	return true;
}

bool:ReadManifest(const JSON:jManifest, const szName[], aRelease[Release])
{
	new szText[HASH_SIZE], iVersion[3];

	if (!json_is_object(jManifest))
	{
		Report("%s: manifest.json is not valid", szName);
		return false;
	}

	new bool:bKnown = json_object_get_number(jManifest, "schema") == MANIFEST_SCHEMA;
	WriteStateNumber("unknown_format", !bKnown, szName);

	if (!bKnown)
	{
		Report("%s: manifest.json has an unknown format, update %s first", szName, PLUGIN_NAME);
		return false;
	}

	json_object_get_string(jManifest, "plugin", szText, charsmax(szText));
	json_object_get_string(jManifest, "version", aRelease[Release_Version], charsmax(aRelease[Release_Version]));

	// The version becomes a part of the address, and a release is never a development build
	if (!equal(szText, szName) || !ParseVersion(aRelease[Release_Version], iVersion) || contain(aRelease[Release_Version], "+") != -1 || !json_object_has_value(jManifest, "files", JSONArray))
	{
		Report("%s: manifest.json is not valid", szName);
		return false;
	}

	new JSON:jFiles = json_object_get_value(jManifest, "files");
	new bool:bValid = true;

	for (new i, iCount = json_array_get_count(jFiles); i < iCount && bValid; i++)
	{
		new JSON:jFile = json_array_get_value(jFiles, i);
		bValid = json_is_object(jFile) && ReadManifestFile(jFile, szName, aRelease);
		json_free(jFile);
	}

	json_free(jFiles);

	if (bValid && !(aRelease[Release_Files] & (1 << File_Plugin)))
	{
		Report("%s: manifest.json does not contain the plugin", szName);
		return false;
	}

	return bValid;
}

bool:ReadManifestFile(const JSON:jFile, const szName[], aRelease[Release])
{
	new szPath[PLATFORM_MAX_PATH], szAsset[NAME_SIZE + 8];

	json_object_get_string(jFile, "path", szPath, charsmax(szPath));
	json_object_get_string(jFile, "asset", szAsset, charsmax(szAsset));

	for (new iFile; iFile < File_Count; iFile++)
	{
		// Nothing but the two files of this plugin can be written, whatever the manifest says
		if (!equal(szPath, fmt("%s/%s.%s", FILE_DIRS[iFile], szName, FILE_EXTENSIONS[iFile]))
			|| !equal(szAsset, fmt("%s.%s", szName, FILE_EXTENSIONS[iFile]))
			|| (aRelease[Release_Files] & (1 << iFile)))
		{
			continue;
		}

		aRelease[Release_Files] |= 1 << iFile;
		aRelease[Release_Sizes][iFile] = json_object_get_number(jFile, "size");

		if (iFile == File_Plugin)
		{
			json_object_get_string(jFile, "sha256", aRelease[Release_PluginHash], charsmax(aRelease[Release_PluginHash]));
		}
		else
		{
			json_object_get_string(jFile, "sha256", aRelease[Release_LangHash], charsmax(aRelease[Release_LangHash]));
		}

		return true;
	}

	Report("%s: manifest.json contains a file that is not allowed: %s", szName, szPath);
	return false;
}

bool:ShouldDownload(const szName[], const szCurrent[], const szLatest[])
{
	new szText[VERSION_SIZE];

	if (IsMajorUpdate(szCurrent, szLatest))
	{
		return false;
	}

	if (!equal(g_szInstall, szName))
	{
		// It cannot restore itself if the new version is broken, so it needs a command
		if (!g_szInstall[0] && (!g_bAutoInstall || equal(szName, "plugin_updater")))
		{
			return false;
		}

		ReadState(szName, "blocked", szText, charsmax(szText));

		if (equal(szText, szLatest))
		{
			if (g_szInstall[0])
			{
				Report("%s: %s did not start or was rolled back, it is installed only by its name", szName, szLatest);
			}

			return false;
		}
	}

	if (!IsStage(szName, STAGE_DOWNLOADED))
	{
		return true;
	}

	ReadState(szName, "target", szText, charsmax(szText));

	if (!equal(szText, szLatest))
	{
		return true;
	}

	// Already here. The command allows to install also what was downloaded automatically
	if (g_szInstall[0])
	{
		WriteRequest(szName);
	}

	return false;
}

// Remembers who wants the update. Only an automatic one depends on pu_auto_install when the map changes
WriteRequest(const szName[])
{
	new szCaller[CALLER_SIZE];
	GetPrintableCaller(szCaller, charsmax(szCaller));

	WriteState(szName, "requested_by", szCaller);
	WriteState(szName, "automatic", g_szInstall[0] ? "" : "1");
}

// The name may be in any encoding, and JSON accepts only valid UTF-8
GetPrintableCaller(szCaller[], const iSize)
{
	copy(szCaller, iSize, g_szCaller);

	for (new i; szCaller[i]; i++)
	{
		if (!(' ' <= szCaller[i] <= '~'))
		{
			szCaller[i] = '?';
		}
	}
}

StartDownload(const szName[], const aRelease[Release])
{
	WriteState(szName, "stage", STAGE_NONE);
	WriteState(szName, "target", aRelease[Release_Version]);
	WriteRequest(szName);
	WriteStateNumber("files", aRelease[Release_Files], szName);
	WriteState(szName, "sha256_plugin", aRelease[Release_PluginHash]);
	WriteState(szName, "sha256_lang", aRelease[Release_LangHash]);
	WriteStateNumber("size_plugin", aRelease[Release_Sizes][File_Plugin], szName);
	WriteStateNumber("size_lang", aRelease[Release_Sizes][File_Lang], szName);

	Report("%s: downloading %s", szName, aRelease[Release_Version]);
	DownloadFile(szName, File_Plugin);
}

DownloadFile(const szName[], const iFile)
{
	new szUrl[256], szVersion[VERSION_SIZE];

	// Not from "latest": a newer release may appear after the manifest has been read
	GetRepositoryUrl(szName, szUrl, charsmax(szUrl));
	ReadState(szName, "target", szVersion, charsmax(szVersion));
	format(szUrl, charsmax(szUrl), "%s/releases/download/v%s/%s.%s", szUrl, szVersion, szName, FILE_EXTENSIONS[iFile]);

	SendRequest(szUrl, szName, iFile);
}

bool:OnFile(const EzHttpRequest:iRequest, const szName[], const iFile)
{
	new szPath[PLATFORM_MAX_PATH], szVersion[VERSION_SIZE];

	if (!IsResponseGood(iRequest, szName))
	{
		return false;
	}

	GetStoredFile(DIR_DOWNLOAD, szName, iFile, szPath, charsmax(szPath));
	delete_file(szPath);
	ezhttp_save_data_to_file(iRequest, szPath);

	if (!IsDownloadGood(szName, iFile))
	{
		delete_file(szPath);
		return false;
	}

	ReportFile(szName, iFile);

	for (new iNext = iFile + 1; iNext < File_Count; iNext++)
	{
		if (ReadStateNumber("files", szName) & (1 << iNext))
		{
			DownloadFile(szName, iNext);
			return true;
		}
	}

	WriteState(szName, "stage", STAGE_DOWNLOADED);
	ReadState(szName, "target", szVersion, charsmax(szVersion));
	log_amx("%s: %s is downloaded and will be installed at the end of the map, requested by %s", szName, szVersion, g_szCaller);
	ShowToCaller(fmt("%s: %s is downloaded and will be installed at the end of the map", szName, szVersion));
	return true;
}

bool:IsDownloadGood(const szName[], const iFile)
{
	new szPath[PLATFORM_MAX_PATH], szExpected[HASH_SIZE], szActual[HASH_SIZE];

	GetStoredFile(DIR_DOWNLOAD, szName, iFile, szPath, charsmax(szPath));

	if (!file_exists(szPath))
	{
		Report("%s: cannot write or find %s", szName, szPath);
		return false;
	}

	if (file_size(szPath) != ReadStateNumber(fmt("size_%s", FILE_KEYS[iFile]), szName))
	{
		Report("%s: %s has a wrong size", szName, szPath);
		return false;
	}

	ReadState(szName, fmt("sha256_%s", FILE_KEYS[iFile]), szExpected, charsmax(szExpected));
	hash_file(szPath, Hash_Sha256, szActual, charsmax(szActual));

	if (!equali(szActual, szExpected))
	{
		Report("%s: %s has a wrong SHA-256", szName, szPath);
		return false;
	}

	return true;
}

// ---- Installing and restoring

InstallDownloaded()
{
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (GetOwnPlugin(i, szName, szCurrent) && IsUpdateReady(szName, szCurrent))
		{
			Install(szName, szCurrent);
		}
	}
}

// After the download the owner may have changed the settings or installed a newer version by hand
bool:IsUpdateReady(const szName[], const szCurrent[])
{
	new szAutomatic[2], szTarget[VERSION_SIZE];

	if (!IsStage(szName, STAGE_DOWNLOADED) || IsExcluded(szName))
	{
		return false;
	}

	ReadState(szName, "automatic", szAutomatic, charsmax(szAutomatic));
	ReadState(szName, "target", szTarget, charsmax(szTarget));

	return (g_bAutoInstall || !szAutomatic[0]) && CompareVersions(szTarget, szCurrent) > 0;
}

Install(const szName[], const szCurrent[])
{
	new szTarget[VERSION_SIZE], szCaller[CALLER_SIZE];
	new iFiles = ReadStateNumber("files", szName);

	for (new iFile; iFile < File_Count; iFile++)
	{
		if ((iFiles & (1 << iFile)) && !IsDownloadGood(szName, iFile))
		{
			WriteState(szName, "stage", STAGE_NONE);
			return;
		}
	}

	ReadState(szName, "target", szTarget, charsmax(szTarget));
	ReadState(szName, "requested_by", szCaller, charsmax(szCaller));

	DeleteStoredFiles(DIR_BACKUP, szName);
	WriteState(szName, "stage", STAGE_INSTALLING);
	WriteState(szName, "previous", szCurrent);

	// Without this record nobody would restore the old files after a crash
	if (!SaveState())
	{
		WriteState(szName, "stage", STAGE_NONE);
		WriteState(szName, "previous", "");
		return;
	}

	if (SwapFiles(szName, iFiles, DIR_DOWNLOAD, DIR_BACKUP))
	{
		WriteState(szName, "stage", STAGE_INSTALLED);
		log_amx("%s: %s is replaced with %s, requested by %s", szName, szCurrent, szTarget, szCaller);
	}
	else
	{
		WriteState(szName, "stage", STAGE_NONE);
		WriteState(szName, "previous", "");
	}

	SaveState();
}

// Puts back the files that the last update has replaced
bool:Restore(const szName[])
{
	new szPath[PLATFORM_MAX_PATH], iFiles;

	for (new iFile; iFile < File_Count; iFile++)
	{
		GetStoredFile(DIR_BACKUP, szName, iFile, szPath, charsmax(szPath));

		if (file_exists(szPath))
		{
			iFiles |= 1 << iFile;
		}
	}

	if (!(iFiles & (1 << File_Plugin)) || !SwapFiles(szName, iFiles, DIR_BACKUP, DIR_DOWNLOAD))
	{
		log_amx("%s: cannot restore the previous version", szName);
		return false;
	}

	DeleteStoredFiles(DIR_DOWNLOAD, szName);
	WriteState(szName, "previous", "");
	return true;
}

// Replaces the files of a plugin with the ones from one directory and moves the old ones to another: all or none
bool:SwapFiles(const szName[], const iFiles, const szFrom[], const szTo[])
{
	new szNew[PLATFORM_MAX_PATH], szLive[PLATFORM_MAX_PATH], szOld[PLATFORM_MAX_PATH];

	for (new iFile; iFile < File_Count; iFile++)
	{
		if (!(iFiles & (1 << iFile)))
		{
			continue;
		}

		GetStoredFile(szFrom, szName, iFile, szNew, charsmax(szNew));
		GetStoredFile(szTo, szName, iFile, szOld, charsmax(szOld));
		GetLiveFile(szName, iFile, szLive, charsmax(szLive));

		if (SwapFile(szNew, szLive, szOld))
		{
			continue;
		}

		log_amx("%s: cannot replace %s", szName, szLive);

		while (--iFile >= 0)
		{
			GetStoredFile(szFrom, szName, iFile, szNew, charsmax(szNew));
			GetStoredFile(szTo, szName, iFile, szOld, charsmax(szOld));
			GetLiveFile(szName, iFile, szLive, charsmax(szLive));

			if (file_exists(szOld))
			{
				SwapFile(szOld, szLive, szNew);
			}
		}

		return false;
	}

	return true;
}

bool:SwapFile(const szNew[], const szLive[], const szOld[])
{
	new bool:bExists = bool:file_exists(szLive);

	// On Windows a file cannot be renamed over an existing one
	delete_file(szOld);

	if (bExists && !rename_file(szLive, szOld, 1))
	{
		return false;
	}

	if (rename_file(szNew, szLive, 1))
	{
		return true;
	}

	if (bExists)
	{
		rename_file(szOld, szLive, 1);
	}

	return false;
}

// Looks for updates that a crash has interrupted
RecoverUpdates()
{
	new szName[NAME_SIZE], bool:bStarting;
	new bool:bCrashed = ReadStateNumber("starting") != 0;
	new JSON:jPlugins = json_object_get_value(g_jState, "plugins");

	if (!json_is_object(jPlugins))
	{
		return;
	}

	for (new i, iCount = json_object_get_count(jPlugins); i < iCount; i++)
	{
		json_object_get_name(jPlugins, i, szName, charsmax(szName));

		if (!IsPluginName(szName))
		{
			continue;
		}

		if (IsStage(szName, STAGE_INSTALLING))
		{
			log_amx("%s: the installation was interrupted", szName);
			Restore(szName);
			WriteState(szName, "stage", STAGE_NONE);
		}
		else if (IsStage(szName, STAGE_INSTALLED))
		{
			if (bCrashed)
			{
				RejectUpdate(szName, "the server stopped while the map was starting");
			}
			else
			{
				bStarting = true;
			}
		}
	}

	json_free(jPlugins);
	WriteStateNumber("starting", bStarting);
	SaveState();
}

// Called when all plugins had time to start
ConfirmUpdates()
{
	new szName[NAME_SIZE], szFile[NAME_SIZE + 8], szTarget[VERSION_SIZE], szPrevious[VERSION_SIZE];
	new szVersion[VERSION_SIZE], szStatus[16];
	new JSON:jPlugins = json_object_get_value(g_jState, "plugins");

	if (json_is_object(jPlugins))
	{
		for (new i, iCount = json_object_get_count(jPlugins); i < iCount; i++)
		{
			json_object_get_name(jPlugins, i, szName, charsmax(szName));

			if (!IsPluginName(szName) || !IsStage(szName, STAGE_INSTALLED))
			{
				continue;
			}

			formatex(szFile, charsmax(szFile), "%s.amxx", szName);
			new iPlugin = find_plugin_byfile(szFile, 0);

			// Not in the list for this map, so it has not been tried yet
			if (iPlugin == -1)
			{
				continue;
			}

			get_plugin(iPlugin, .version = szVersion, .len3 = charsmax(szVersion), .status = szStatus, .len5 = charsmax(szStatus));
			ReadState(szName, "target", szTarget, charsmax(szTarget));

			if (!equal(szVersion, szTarget) || equal(szStatus, "bad load") || equal(szStatus, "error"))
			{
				RejectUpdate(szName, "the new version did not start");
				continue;
			}

			ReadState(szName, "previous", szPrevious, charsmax(szPrevious));
			WriteState(szName, "stage", STAGE_NONE);
			WriteState(szName, "failed", "");
			TrieSetCell(g_tUpdated, szName, 1);
			log_amx("%s: %s has started, %s is kept for a rollback", szName, szTarget, szPrevious);
		}

		json_free(jPlugins);
	}

	WriteStateNumber("starting", 0);
	SaveState();
}

RejectUpdate(const szName[], const szReason[])
{
	new szTarget[VERSION_SIZE], szPrevious[VERSION_SIZE];

	ReadState(szName, "target", szTarget, charsmax(szTarget));
	ReadState(szName, "previous", szPrevious, charsmax(szPrevious));
	log_amx("%s: %s is rejected: %s", szName, szTarget, szReason);

	if (Restore(szName))
	{
		TrieSetString(g_tRestored, szName, szPrevious);
		log_amx("%s: %s is restored and will work from the next map", szName, szPrevious);
	}

	WriteState(szName, "stage", STAGE_NONE);
	WriteState(szName, "blocked", szTarget);
	WriteState(szName, "failed", szTarget);
}

RollBack(const id, const szName[])
{
	new szVersion[VERSION_SIZE], szPrevious[VERSION_SIZE], szCaller[CALLER_SIZE], szCurrent[VERSION_SIZE];

	if (!g_bReady || g_bChecking)
	{
		Reply(id, "PU_BUSY");
		return;
	}

	DescribeCaller(id, szCaller, charsmax(szCaller));
	FindPlugin(szName, szCurrent);

	if (IsUpdateReady(szName, szCurrent))
	{
		ReadState(szName, "target", szVersion, charsmax(szVersion));
		DeleteStoredFiles(DIR_DOWNLOAD, szName);
		WriteState(szName, "stage", STAGE_NONE);
		WriteState(szName, "blocked", szVersion);
		SaveState();

		log_amx("%s: the update to %s is cancelled by %s", szName, szVersion, szCaller);
		Reply(id, "PU_CANCELLED", szName, szVersion);
		return;
	}

	ReadState(szName, "previous", szPrevious, charsmax(szPrevious));

	if (!szPrevious[0] || !Restore(szName))
	{
		Reply(id, "PU_NO_BACKUP", szName);
		return;
	}

	WriteState(szName, "stage", STAGE_NONE);
	WriteState(szName, "blocked", szCurrent);
	SaveState();

	TrieSetString(g_tRestored, szName, szPrevious);
	TrieDeleteKey(g_tUpdated, szName);

	log_amx("%s: %s is rolled back to %s by %s", szName, szCurrent, szPrevious, szCaller);
	Reply(id, "PU_ROLLED_BACK", szName, szPrevious);
}

// ---- Messages

// Finds the message that describes the plugin. Returns true if the admins should see it without asking
bool:GetStatus(const szName[], const szCurrent[], szKey[], const iKeySize, szVersion[VERSION_SIZE])
{
	new szText[VERSION_SIZE];

	ReadState(szName, "latest", szVersion, charsmax(szVersion));

	if (IsExcluded(szName))
	{
		copy(szKey, iKeySize, "PU_EXCLUDED");
		return false;
	}

	if (ReadStateNumber("unknown_format", szName))
	{
		copy(szKey, iKeySize, "PU_OUTDATED");
		return true;
	}

	if (IsUpdateReady(szName, szCurrent))
	{
		ReadState(szName, "target", szVersion, charsmax(szVersion));
		copy(szKey, iKeySize, "PU_DOWNLOADED");
		return true;
	}

	ReadState(szName, "failed", szText, charsmax(szText));

	if (szText[0] && equal(szText, szVersion) && CompareVersions(szVersion, szCurrent) > 0)
	{
		copy(szKey, iKeySize, "PU_NOT_STARTED");
		return true;
	}

	if (TrieKeyExists(g_tRestored, szName))
	{
		copy(szVersion, charsmax(szVersion), szCurrent);
		copy(szKey, iKeySize, "PU_ROLLED_BACK");
		return false;
	}

	if (!szVersion[0])
	{
		copy(szKey, iKeySize, "PU_UNKNOWN");
		return false;
	}

	if (CompareVersions(szVersion, szCurrent) <= 0)
	{
		copy(szKey, iKeySize, "PU_LATEST");
		return false;
	}

	copy(szKey, iKeySize, IsMajorUpdate(szCurrent, szVersion) ? "PU_MAJOR" : "PU_AVAILABLE");
	ReadState(szName, "blocked", szText, charsmax(szText));

	// Whoever has rolled the version back knows about it
	return !equal(szText, szVersion);
}

ReportToChat(const id)
{
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], szKey[32];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (!GetOwnPlugin(i, szName, szCurrent))
		{
			continue;
		}

		if (TrieKeyExists(g_tUpdated, szName))
		{
			s32_print(id, "%l", "PU_UPDATED", szName, szCurrent);
		}

		if (GetStatus(szName, szCurrent, szKey, charsmax(szKey), szVersion))
		{
			s32_print(id, "%l", szKey, szName, szVersion);
		}
	}
}

PrintList(const id)
{
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], szKey[32], szUrl[256];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (!GetOwnPlugin(i, szName, szCurrent))
		{
			continue;
		}

		GetStatus(szName, szCurrent, szKey, charsmax(szKey), szVersion);
		console_print(id, "%s %s: %L", szName, szCurrent, id, szKey, szName, szVersion);

		if (equal(szKey, "PU_MAJOR"))
		{
			GetRepositoryUrl(szName, szUrl, charsmax(szUrl));
			console_print(id, "  %s/releases", szUrl);
		}
	}
}

// Writes the progress to the log, which is also shown in the server console, and to the admin who waits for it
Report(const szFormat[], any:...)
{
	new szText[256];
	vformat(szText, charsmax(szText), szFormat, 2);
	log_amx("%s", szText);
	ShowToCaller(szText);
}

// The same for what an owner does not need every day: it gets into the log only if the plugin runs in debug mode
ReportDetail(const szFormat[], any:...)
{
	new szText[256];
	vformat(szText, charsmax(szText), szFormat, 2);

	if (plugin_flags() & AMX_FLAG_DEBUG)
	{
		log_amx("%s", szText);
	}

	ShowToCaller(szText);
}

ShowToCaller(const szText[])
{
	new id = (g_bChecking && !g_bAutomatic) ? FindCaller() : 0;

	if (id)
	{
		console_print(id, "[%s] %s", PLUGIN_NAME, szText);
	}
}

ReportFile(const szName[], const iFile)
{
	new iFiles = ReadStateNumber("files", szName);
	new iNumber, iCount;

	for (new i; i < File_Count; i++)
	{
		if (iFiles & (1 << i))
		{
			iCount++;
			iNumber += (i <= iFile) ? 1 : 0;
		}
	}

	Report("%s: [%d/%d] %s.%s, %d bytes, SHA-256 matches", szName, iNumber, iCount, szName, FILE_EXTENSIONS[iFile],
		ReadStateNumber(fmt("size_%s", FILE_KEYS[iFile]), szName));
}

// Returns 0 for the server console and for an admin who has left
FindCaller()
{
	return g_iCaller ? find_player("k", g_iCaller) : 0;
}

Reply(const id, const szKey[], const szName[] = "", const szVersion[] = "")
{
	console_print(id, "%L", id, szKey, szName, szVersion);
}

DescribeCaller(const id, szCaller[], const iSize)
{
	if (!id)
	{
		copy(szCaller, iSize, "the server console");
		return;
	}

	formatex(szCaller, iSize, "%N", id);
}

// ---- Plugins and versions

// The version is the one that is installed: after a rollback it differs from the running one until the map changes
bool:GetOwnPlugin(const iPlugin, szName[NAME_SIZE], szVersion[VERSION_SIZE])
{
	new szFile[PLATFORM_MAX_PATH], szAuthor[32], iVersion[3];

	get_plugin(iPlugin, szFile, charsmax(szFile), .version = szVersion, .len3 = charsmax(szVersion), .author = szAuthor, .len4 = charsmax(szAuthor));

	new iLength = strlen(szFile) - strlen(".amxx");

	if (!equal(szAuthor, PLUGIN_AUTHOR) || iLength <= 0 || iLength >= NAME_SIZE || !equal(szFile[iLength], ".amxx"))
	{
		return false;
	}

	copy(szName, iLength, szFile);

	if (!IsPluginName(szName) || !ParseVersion(szVersion, iVersion))
	{
		return false;
	}

	TrieGetString(g_tRestored, szName, szVersion, charsmax(szVersion));
	return true;
}

FindPlugin(const szName[], szVersion[VERSION_SIZE] = "")
{
	new szFound[NAME_SIZE];
	new iPlugin = find_plugin_byfile(fmt("%s.amxx", szName), 0);

	return (iPlugin != -1 && GetOwnPlugin(iPlugin, szFound, szVersion)) ? iPlugin : -1;
}

// The name becomes a part of paths and addresses, so it is checked strictly
bool:IsPluginName(const szName[])
{
	new i;

	for (; szName[i]; i++)
	{
		if (!('a' <= szName[i] <= 'z') && !('0' <= szName[i] <= '9') && szName[i] != '_')
		{
			return false;
		}
	}

	return i > 0;
}

bool:IsExcluded(const szName[])
{
	new szLeft[256], szWord[NAME_SIZE + 8];
	copy(szLeft, charsmax(szLeft), g_szExclude);

	while (szLeft[0])
	{
		strtok2(szLeft, szWord, charsmax(szWord), szLeft, charsmax(szLeft), ' ', TRIM_FULL);
		replace_string(szWord, charsmax(szWord), ".amxx", "", false);

		if (equali(szWord, szName))
		{
			return true;
		}
	}

	return false;
}

GetRepositoryUrl(const szName[], szUrl[], const iSize)
{
	new szRepository[NAME_SIZE];

	copy(szRepository, charsmax(szRepository), szName);
	replace_string(szRepository, charsmax(szRepository), "_", "-");
	formatex(szUrl, iSize, "%s/%s", PU_BASE_URL, szRepository);
}

// Accepts X.Y.Z. A development build looks like X.Y.Z+commit and counts as X.Y.Z
bool:ParseVersion(const szVersion[], iVersion[3])
{
	new iPart, iDigits;

	for (new i; szVersion[i] && szVersion[i] != '+'; i++)
	{
		if ('0' <= szVersion[i] <= '9' && iDigits < 5)
		{
			iVersion[iPart] = iVersion[iPart] * 10 + szVersion[i] - '0';
			iDigits++;
		}
		else if (szVersion[i] == '.' && iDigits && iPart < 2)
		{
			iPart++;
			iDigits = 0;
		}
		else
		{
			return false;
		}
	}

	return iPart == 2 && iDigits;
}

CompareVersions(const szFirst[], const szSecond[])
{
	new iFirst[3], iSecond[3];

	ParseVersion(szFirst, iFirst);
	ParseVersion(szSecond, iSecond);

	for (new i; i < sizeof(iFirst); i++)
	{
		if (iFirst[i] != iSecond[i])
		{
			return iFirst[i] - iSecond[i];
		}
	}

	return 0;
}

bool:IsMajorUpdate(const szCurrent[], const szLatest[])
{
	new iCurrent[3], iLatest[3];

	ParseVersion(szCurrent, iCurrent);
	ParseVersion(szLatest, iLatest);
	return iLatest[0] != iCurrent[0];
}

// ---- Files and state

GetStorePath(const szPart[], szPath[], const iSize)
{
	get_localinfo("amxx_datadir", szPath, iSize);
	add(szPath, iSize, "/plugin_updater");

	if (szPart[0])
	{
		add(szPath, iSize, "/");
		add(szPath, iSize, szPart);
	}
}

GetStoredFile(const szDir[], const szName[], const iFile, szPath[], const iSize)
{
	GetStorePath(fmt("%s/%s.%s", szDir, szName, FILE_EXTENSIONS[iFile]), szPath, iSize);
}

GetLiveFile(const szName[], const iFile, szPath[], const iSize)
{
	get_localinfo(iFile == File_Plugin ? "amxx_pluginsdir" : "amxx_datadir", szPath, iSize);
	add(szPath, iSize, fmt("%s/%s.%s", iFile == File_Plugin ? "" : "/lang", szName, FILE_EXTENSIONS[iFile]));
}

DeleteStoredFiles(const szDir[], const szName[])
{
	new szPath[PLATFORM_MAX_PATH];

	for (new iFile; iFile < File_Count; iFile++)
	{
		GetStoredFile(szDir, szName, iFile, szPath, charsmax(szPath));
		delete_file(szPath);
	}
}

LoadState()
{
	new szPath[PLATFORM_MAX_PATH];

	// The second file remains if the server has crashed while the first one was being replaced
	for (new i; i < 2; i++)
	{
		GetStorePath(i ? "state.old" : "state.json", szPath, charsmax(szPath));
		g_jState = file_exists(szPath) ? json_parse(szPath, true) : Invalid_JSON;

		if (json_is_object(g_jState))
		{
			return;
		}

		if (g_jState != Invalid_JSON)
		{
			json_free(g_jState);
		}
	}

	g_jState = json_init_object();
}

bool:SaveState()
{
	new szNew[PLATFORM_MAX_PATH], szPath[PLATFORM_MAX_PATH], szOld[PLATFORM_MAX_PATH];

	GetStorePath("state.new", szNew, charsmax(szNew));
	GetStorePath("state.json", szPath, charsmax(szPath));
	GetStorePath("state.old", szOld, charsmax(szOld));

	if (json_serial_to_file(g_jState, szNew, true) && SwapFile(szNew, szPath, szOld))
	{
		return true;
	}

	log_amx("Cannot write %s", szPath);
	return false;
}

ReadState(const szName[], const szKey[], szValue[], const iSize)
{
	json_object_get_string(g_jState, fmt("plugins.%s.%s", szName, szKey), szValue, iSize, true);
}

WriteState(const szName[], const szKey[], const szValue[])
{
	json_object_set_string(g_jState, fmt("plugins.%s.%s", szName, szKey), szValue, true);
}

// Without a name these two work with the values that do not belong to one plugin
ReadStateNumber(const szKey[], const szName[] = "")
{
	new szPath[96];
	GetNumberPath(szKey, szName, szPath, charsmax(szPath));
	return json_object_get_number(g_jState, szPath, true);
}

WriteStateNumber(const szKey[], const iValue, const szName[] = "")
{
	new szPath[96];
	GetNumberPath(szKey, szName, szPath, charsmax(szPath));
	json_object_set_number(g_jState, szPath, iValue, true);
}

GetNumberPath(const szKey[], const szName[], szPath[], const iSize)
{
	if (szName[0])
	{
		formatex(szPath, iSize, "plugins.%s.%s", szName, szKey);
	}
	else
	{
		copy(szPath, iSize, szKey);
	}
}

bool:IsStage(const szName[], const szStage[])
{
	new szText[16];
	ReadState(szName, "stage", szText, charsmax(szText));
	return bool:equal(szText, szStage);
}
