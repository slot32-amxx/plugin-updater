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

#if S32_VERSION < 10500
	#error This plugin needs slot32.inc 1.5.0 or newer
#endif

new const PLUGIN_NAME[] = "PluginUpdater";
new const PLUGIN_VERSION[] = "1.2.0";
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

new const COMMAND_USAGE[] = "<check | list | install <name or all> [version] | rollback <name>>";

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

// What is requested besides the files of a release
const REQUEST_VERSIONS = -1;
const REQUEST_LATEST = -2;
const REQUEST_MANIFEST = -3;

enum _:RequestData
{
	Request_Name[NAME_SIZE],
	Request_File,
	Request_Version[VERSION_SIZE]
};

// The newest releases for a plugin, empty if it already has them. A major one has another first number
enum _:Offer
{
	Offer_Regular[VERSION_SIZE],
	Offer_Major[VERSION_SIZE]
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
// SHA-256 of the plugins that the server has loaded or the updater has restored. If the file is another one now,
// somebody has replaced it by hand, and its version is not known until the next map
new Trie:g_tLoaded;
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
// The number after the name in the command. Nothing else confirms a major version
new g_szConfirmed[VERSION_SIZE];

// Runs before plugin_init of the other plugins: if one of them crashes the server there, the next start knows it.
// Not in plugin_natives: get_localinfo there breaks the loading of the plugins below this one, AMX Mod X keeps
// a pointer to the plugins directory in the same static buffers of the engine
public plugin_precache()
{
	new szPath[PLATFORM_MAX_PATH];

	g_tUpdated = TrieCreate();
	g_tRestored = TrieCreate();
	g_tLoaded = TrieCreate();

	GetStorePath("", szPath, charsmax(szPath));
	mkdir(szPath);
	GetStorePath(DIR_DOWNLOAD, szPath, charsmax(szPath));
	mkdir(szPath);
	GetStorePath(DIR_BACKUP, szPath, charsmax(szPath));
	mkdir(szPath);

	LoadState();
	RememberPlugins();
	RecoverUpdates();
}

public plugin_init()
{
	register_plugin(PLUGIN_NAME, PLUGIN_VERSION, PLUGIN_AUTHOR);
	register_dictionary("common.txt");
	s32_register_dictionary("plugin_updater.txt");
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
		StartCheck("", "");
	}
}

public CmdUpdater(const id)
{
	new szAction[16], szName[NAME_SIZE], szVersion[VERSION_SIZE], iVersion[3];

	if (!HasAccess(id))
	{
		Reply(id, "NO_ACC_COM");
		return PLUGIN_HANDLED;
	}

	read_argv(1, szAction, charsmax(szAction));
	read_argv(2, szName, charsmax(szName));
	read_argv(3, szVersion, charsmax(szVersion));
	strtolower(szName);

	if (equal(szAction, "list"))
	{
		PrintList(id);
	}
	else if (equal(szAction, "check"))
	{
		CheckByCommand(id, "", "");
	}
	else if (equal(szAction, "install") && szName[0] && (!szVersion[0] || (!equal(szName, "all") && ParseVersion(szVersion, iVersion))))
	{
		if (!equal(szName, "all") && !IsKnownPlugin(id, szName))
		{
			return PLUGIN_HANDLED;
		}

		CheckByCommand(id, szName, szVersion);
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

CheckByCommand(const id, const szInstall[], const szConfirmed[])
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
	StartCheck(szInstall, szConfirmed);
}

StartCheck(const szInstall[], const szConfirmed[])
{
	new szName[NAME_SIZE], szVersion[VERSION_SIZE];

	copy(g_szInstall, charsmax(g_szInstall), szInstall);
	copy(g_szConfirmed, charsmax(g_szConfirmed), szConfirmed);
	g_bChecking = true;
	g_bFailed = false;

	if (g_szInstall[0])
	{
		log_amx("Looking for updates to install: %s%s%s, requested by %s", g_szInstall, g_szConfirmed[0] ? " " : "", g_szConfirmed, g_szCaller);
		ShowToCaller(fmt("Looking for updates to install: %s%s%s", g_szInstall, g_szConfirmed[0] ? " " : "", g_szConfirmed));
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

		// The latest release may be a major one and hide the others, so the versions are in a file of their own.
		// It is in the release "dev", because the files of the other releases never change
		SendRequest("releases/download/dev/versions.json", szName, REQUEST_VERSIONS);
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
	json_object_set_string(g_jState, "interrupted.version", g_szConfirmed, true);
	json_object_set_string(g_jState, "interrupted.requested_by", szCaller, true);
	log_amx("The map has changed during the download, it will be repeated on the next one: %s", g_szInstall);
}

ResumeInstall()
{
	new szInstall[NAME_SIZE], szConfirmed[VERSION_SIZE];
	json_object_get_string(g_jState, "interrupted.install", szInstall, charsmax(szInstall), true);
	json_object_get_string(g_jState, "interrupted.version", szConfirmed, charsmax(szConfirmed), true);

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
	StartCheck(szInstall, szConfirmed);
}

bool:IsWholeLine()
{
	return !g_szInstall[0] || equal(g_szInstall, "all");
}

// The path is inside the repository of the plugin
SendRequest(const szPath[], const szName[], const iFile, const szVersion[] = "")
{
	new aRequest[RequestData], szUrl[256];
	new EzHttpOptions:iOptions = ezhttp_create_options();

	copy(aRequest[Request_Name], charsmax(aRequest[Request_Name]), szName);
	aRequest[Request_File] = iFile;
	copy(aRequest[Request_Version], charsmax(aRequest[Request_Version]), szVersion);
	GetRepositoryUrl(szName, szUrl, charsmax(szUrl));
	format(szUrl, charsmax(szUrl), "%s/%s", szUrl, szPath);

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

	new bool:bDone;

	switch (aRequest[Request_File])
	{
		case REQUEST_VERSIONS: bDone = OnVersions(iRequest, aRequest[Request_Name]);
		case REQUEST_LATEST: bDone = OnLatest(iRequest, aRequest[Request_Name]);
		case REQUEST_MANIFEST: bDone = OnManifest(iRequest, aRequest[Request_Name], aRequest[Request_Version]);
		default: bDone = OnFile(iRequest, aRequest[Request_Name], aRequest[Request_File]);
	}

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

bool:IsMissing(const EzHttpRequest:iRequest)
{
	return ezhttp_get_error_code(iRequest) == EZH_OK && ezhttp_get_http_code(iRequest) == HTTP_NOT_FOUND;
}

JSON:ParseResponse(const EzHttpRequest:iRequest)
{
	static szData[4096];
	ezhttp_get_data(iRequest, szData, charsmax(szData));
	return json_parse(szData);
}

// versions.json names the newest release for every first number
bool:OnVersions(const EzHttpRequest:iRequest, const szName[])
{
	new szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], aOffer[Offer];

	// The plugin has had no releases since the file was introduced
	if (IsMissing(iRequest))
	{
		SendRequest("releases/latest/download/manifest.json", szName, REQUEST_LATEST);
		return true;
	}

	if (!IsResponseGood(iRequest, szName))
	{
		return false;
	}

	new JSON:jVersions = ParseResponse(iRequest);
	new bool:bValid = FindPlugin(szName, szCurrent) != -1 && ReadVersions(jVersions, szName, szCurrent);

	if (jVersions != Invalid_JSON)
	{
		json_free(jVersions);
	}

	if (!bValid)
	{
		return false;
	}

	ReportOffer(szName, szCurrent, aOffer);

	if (ChooseVersion(szName, aOffer, szVersion))
	{
		SendRequest(fmt("releases/download/v%s/manifest.json", szVersion), szName, REQUEST_MANIFEST, szVersion);
	}

	return true;
}

bool:ReadVersions(const JSON:jVersions, const szName[], const szCurrent[])
{
	new szText[VERSION_SIZE], szLatest[VERSION_SIZE], szRegular[VERSION_SIZE];

	if (!CheckFormat(jVersions, szName, "versions.json"))
	{
		return false;
	}

	new JSON:jList = json_object_get_value(jVersions, "versions");
	new bool:bValid = json_is_array(jList);

	for (new i, iCount = bValid ? json_array_get_count(jList) : 0; i < iCount && bValid; i++)
	{
		json_array_get_string(jList, i, szText, charsmax(szText));
		bValid = IsReleaseVersion(szText);

		CopyNewer(szLatest, szText);

		if (!IsMajorUpdate(szCurrent, szText))
		{
			CopyNewer(szRegular, szText);
		}
	}

	if (jList != Invalid_JSON)
	{
		json_free(jList);
	}

	if (!bValid)
	{
		Report("%s: versions.json is not valid", szName);
		return false;
	}

	WriteState(szName, "latest", szLatest);
	WriteState(szName, "regular", szRegular);
	return true;
}

// Without versions.json only the latest release is known
bool:OnLatest(const EzHttpRequest:iRequest, const szName[])
{
	new aRelease[Release], szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], aOffer[Offer];

	// Not an error: the plugin may have no releases for the updater yet
	if (IsMissing(iRequest))
	{
		ReportDetail("%s: the latest release has no manifest.json", szName);
		return true;
	}

	if (!ReadRelease(iRequest, szName, aRelease) || FindPlugin(szName, szCurrent) == -1)
	{
		return false;
	}

	WriteState(szName, "latest", aRelease[Release_Version]);
	ReportOffer(szName, szCurrent, aOffer);

	if (ChooseVersion(szName, aOffer, szVersion) && equal(szVersion, aRelease[Release_Version]) && ShouldDownload(szName, szCurrent, szVersion))
	{
		StartDownload(szName, aRelease);
	}

	return true;
}

bool:OnManifest(const EzHttpRequest:iRequest, const szName[], const szVersion[])
{
	new aRelease[Release], szCurrent[VERSION_SIZE];

	if (!ReadRelease(iRequest, szName, aRelease) || FindPlugin(szName, szCurrent) == -1)
	{
		return false;
	}

	if (!equal(aRelease[Release_Version], szVersion))
	{
		Report("%s: manifest.json is not valid", szName);
		return false;
	}

	if (ShouldDownload(szName, szCurrent, szVersion))
	{
		StartDownload(szName, aRelease);
	}

	return true;
}

bool:ReadRelease(const EzHttpRequest:iRequest, const szName[], aRelease[Release])
{
	if (!IsResponseGood(iRequest, szName))
	{
		return false;
	}

	new JSON:jManifest = ParseResponse(iRequest);
	new bool:bValid = ReadManifest(jManifest, szName, aRelease);

	if (jManifest != Invalid_JSON)
	{
		json_free(jManifest);
	}

	return bValid;
}

// Both files begin with the same fields
bool:CheckFormat(const JSON:jFile, const szName[], const szFile[])
{
	new szText[NAME_SIZE];

	if (!json_is_object(jFile))
	{
		Report("%s: %s is not valid", szName, szFile);
		return false;
	}

	new bool:bKnown = json_object_get_number(jFile, "schema") == MANIFEST_SCHEMA;
	WriteStateNumber("unknown_format", !bKnown, szName);

	if (!bKnown)
	{
		Report("%s: %s has an unknown format, update %s first", szName, szFile, PLUGIN_NAME);
		return false;
	}

	json_object_get_string(jFile, "plugin", szText, charsmax(szText));

	if (!equal(szText, szName))
	{
		Report("%s: %s is not valid", szName, szFile);
		return false;
	}

	return true;
}

// The version becomes a part of the address, and a release is never a development build
bool:IsReleaseVersion(const szVersion[])
{
	new iVersion[3];
	return ParseVersion(szVersion, iVersion) && contain(szVersion, "+") == -1;
}

bool:ReadManifest(const JSON:jManifest, const szName[], aRelease[Release])
{
	if (!CheckFormat(jManifest, szName, "manifest.json"))
	{
		return false;
	}

	json_object_get_string(jManifest, "version", aRelease[Release_Version], charsmax(aRelease[Release_Version]));

	if (!IsReleaseVersion(aRelease[Release_Version]) || !json_object_has_value(jManifest, "files", JSONArray))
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

// Fills in what the state file knows about newer releases. PluginUpdater 1.0 wrote only the latest one
GetOffer(const szName[], const szCurrent[], aOffer[Offer])
{
	new const KEYS[][] = { "latest", "regular" };
	new szVersion[VERSION_SIZE];

	aOffer[Offer_Regular][0] = aOffer[Offer_Major][0] = EOS;

	for (new i; i < sizeof(KEYS); i++)
	{
		ReadState(szName, KEYS[i], szVersion, charsmax(szVersion));

		if (!szVersion[0] || CompareVersions(szVersion, szCurrent) <= 0)
		{
			continue;
		}

		if (!IsMajorUpdate(szCurrent, szVersion))
		{
			CopyNewer(aOffer[Offer_Regular], szVersion);
		}
		else
		{
			CopyNewer(aOffer[Offer_Major], szVersion);
		}
	}
}

ReportOffer(const szName[], const szCurrent[], aOffer[Offer])
{
	GetOffer(szName, szCurrent, aOffer);

	if (aOffer[Offer_Regular][0])
	{
		Report("%s: %s is available, installed %s", szName, aOffer[Offer_Regular], szCurrent);
	}

	if (aOffer[Offer_Major][0])
	{
		Report("%s: %s is available, installed %s", szName, aOffer[Offer_Major], szCurrent);
	}
}

// A major version is chosen only by its number: the admin has to confirm exactly the version from the warning
bool:ChooseVersion(const szName[], const aOffer[Offer], szVersion[VERSION_SIZE])
{
	if (g_szConfirmed[0])
	{
		copy(szVersion, charsmax(szVersion), g_szConfirmed);

		if (equal(szVersion, aOffer[Offer_Regular]) || equal(szVersion, aOffer[Offer_Major]))
		{
			return true;
		}

		Report("%s: %s is not among the versions that can be installed now", szName, szVersion);
		return false;
	}

	if (g_szInstall[0] && aOffer[Offer_Major][0])
	{
		Report("%s: %s is a major version, it is installed only by its name and number", szName, aOffer[Offer_Major]);
	}

	copy(szVersion, charsmax(szVersion), aOffer[Offer_Regular]);
	return szVersion[0] != EOS;
}

bool:ShouldDownload(const szName[], const szCurrent[], const szVersion[])
{
	new szTarget[VERSION_SIZE], szAutomatic[2];

	if (!equal(g_szInstall, szName))
	{
		// It cannot restore itself if the new version is broken, so it needs a command
		if (!g_szInstall[0] && (!g_bAutoInstall || equal(szName, "plugin_updater")))
		{
			return false;
		}

		if (IsMarked(szName, "blocked", szVersion))
		{
			if (g_szInstall[0])
			{
				Report("%s: %s did not start or was rolled back, it is installed only by its name", szName, szVersion);
			}

			return false;
		}
	}

	if (!IsAsLoaded(szName))
	{
		Report("%s: the plugin was replaced by hand, %s is not downloaded until the next map", szName, szVersion);
		return false;
	}

	if (!IsStage(szName, STAGE_DOWNLOADED))
	{
		return true;
	}

	ReadState(szName, "target", szTarget, charsmax(szTarget));

	if (!equal(szTarget, szVersion))
	{
		if (!IsUpdateReady(szName, szCurrent))
		{
			return true;
		}

		ReadState(szName, "automatic", szAutomatic, charsmax(szAutomatic));

		// The download may fail or the map may change before its end. What an admin has asked for must not get lost with it
		if (!g_szInstall[0] && !szAutomatic[0])
		{
			return false;
		}

		// A major version that somebody has confirmed is not replaced with a regular one, unless its number is named
		return g_szConfirmed[0] || !IsMajorUpdate(szCurrent, szTarget);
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
	new szVersion[VERSION_SIZE];

	// Not from "latest": a newer release may appear after the manifest has been read
	ReadState(szName, "target", szVersion, charsmax(szVersion));
	SendRequest(fmt("releases/download/v%s/%s.%s", szVersion, szName, FILE_EXTENSIONS[iFile]), szName, iFile);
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
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE], szTarget[VERSION_SIZE];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (!GetOwnPlugin(i, szName, szCurrent) || !IsUpdateWanted(szName, szCurrent))
		{
			continue;
		}

		if (IsAsLoaded(szName))
		{
			Install(szName, szCurrent);
			continue;
		}

		ReadState(szName, "target", szTarget, charsmax(szTarget));
		DeleteStoredFiles(DIR_DOWNLOAD, szName);
		WriteState(szName, "stage", STAGE_NONE);
		log_amx("%s: the plugin was replaced by hand, %s is not installed", szName, szTarget);
	}
}

bool:IsUpdateReady(const szName[], const szCurrent[])
{
	return IsUpdateWanted(szName, szCurrent) && IsAsLoaded(szName);
}

// After the download the owner may have changed the settings or installed a newer version by hand
bool:IsUpdateWanted(const szName[], const szCurrent[])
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
	new szTarget[VERSION_SIZE], szCaller[CALLER_SIZE], szHash[HASH_SIZE];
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
	WriteState(szName, "installed", szTarget);

	for (new iFile; iFile < File_Count; iFile++)
	{
		ReadState(szName, fmt("sha256_%s", FILE_KEYS[iFile]), szHash, charsmax(szHash));
		WriteState(szName, fmt("installed_sha256_%s", FILE_KEYS[iFile]), szHash);
	}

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

// Puts back the files that the last update has replaced. The caller has checked that the plugin is still from that update
bool:Restore(const szName[], const szInstalled[])
{
	new szPath[PLATFORM_MAX_PATH], szBackup[PLATFORM_MAX_PATH], szHash[HASH_SIZE], szActual[HASH_SIZE], iFiles;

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

	RememberPlugin(szName);

	// The owner may have changed the texts since the update
	GetStoredFile(DIR_DOWNLOAD, szName, File_Lang, szPath, charsmax(szPath));
	GetInstalledHash(szName, szInstalled, File_Lang, szHash);

	if ((iFiles & (1 << File_Lang)) && GetFileHash(szPath, szActual) && !equali(szActual, szHash))
	{
		GetStoredFile(DIR_BACKUP, szName, File_Lang, szBackup, charsmax(szBackup));

		if (rename_file(szPath, szBackup, 1))
		{
			log_amx("%s: the replaced language file is kept: %s", szName, szBackup);
		}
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
	new szName[NAME_SIZE], szTarget[VERSION_SIZE], bool:bStarting;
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
			RestorePrevious(szName);
			WriteState(szName, "stage", STAGE_NONE);
		}
		else if (IsStage(szName, STAGE_INSTALLED))
		{
			if (bCrashed)
			{
				RejectUpdate(szName, "the server stopped while the map was starting");
			}
			else if (!IsLeftByUpdate(szName))
			{
				ReadState(szName, "target", szTarget, charsmax(szTarget));
				WriteState(szName, "stage", STAGE_NONE);
				log_amx("%s: the plugin was replaced by hand, the update to %s is forgotten", szName, szTarget);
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
			WriteState(szName, GetMark("failed", szPrevious, szTarget), "");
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

	RestorePrevious(szName);
	WriteState(szName, "stage", STAGE_NONE);
	WriteState(szName, GetMark("blocked", szPrevious, szTarget), szTarget);
	WriteState(szName, GetMark("failed", szPrevious, szTarget), szTarget);
}

// Used only until the update is confirmed, so "target" is the version that was being installed
RestorePrevious(const szName[])
{
	new szTarget[VERSION_SIZE], szPrevious[VERSION_SIZE];

	if (!IsLeftByUpdate(szName))
	{
		log_amx("%s: the plugin was replaced by hand, nothing is restored", szName);
		return;
	}

	ReadState(szName, "target", szTarget, charsmax(szTarget));
	ReadState(szName, "previous", szPrevious, charsmax(szPrevious));

	if (Restore(szName, szTarget))
	{
		// The other version is already loaded
		TrieSetString(g_tRestored, szName, szPrevious);
		log_amx("%s: %s is restored and will work from the next map", szName, szPrevious);
	}
}

// Whether the plugin in place comes from the update that is not confirmed yet, and not from the owner
bool:IsLeftByUpdate(const szName[])
{
	new szPath[PLATFORM_MAX_PATH], szLive[HASH_SIZE], szHash[HASH_SIZE];

	GetLiveFile(szName, File_Plugin, szPath, charsmax(szPath));
	GetFileHash(szPath, szLive);
	ReadState(szName, "sha256_plugin", szHash, charsmax(szHash));

	if (!szHash[0] || equali(szLive, szHash))
	{
		return true;
	}

	if (!IsStage(szName, STAGE_INSTALLING))
	{
		return false;
	}

	// The server may have stopped between two files: the plugin is missing, or it is still the old one
	if (!file_exists(szPath))
	{
		return true;
	}

	GetStoredFile(DIR_BACKUP, szName, File_Plugin, szPath, charsmax(szPath));
	return !GetFileHash(szPath, szHash) || equali(szLive, szHash);
}

// A major version has marks of its own, otherwise a rejected regular one would be forgotten and installed again
GetMark(const szMark[], const szFrom[], const szVersion[])
{
	new szKey[16];
	formatex(szKey, charsmax(szKey), "%s%s", szMark, IsMajorUpdate(szFrom, szVersion) ? "_major" : "");
	return szKey;
}

bool:IsMarked(const szName[], const szMark[], const szVersion[])
{
	new szRegular[VERSION_SIZE], szMajor[VERSION_SIZE];

	ReadState(szName, szMark, szRegular, charsmax(szRegular));
	ReadState(szName, fmt("%s_major", szMark), szMajor, charsmax(szMajor));
	return szVersion[0] && (equal(szRegular, szVersion) || equal(szMajor, szVersion));
}

// The files may have been replaced by hand after the update, then the backup is not the previous version any more
bool:IsBackupRight(const szName[], const szCurrent[])
{
	new szInstalled[VERSION_SIZE], szPath[PLATFORM_MAX_PATH], szLive[HASH_SIZE], szHash[HASH_SIZE];
	ReadState(szName, "installed", szInstalled, charsmax(szInstalled));

	if (szInstalled[0])
	{
		if (!equal(szInstalled, szCurrent))
		{
			return false;
		}
	}
	else
	{
		// PluginUpdater 1.0 did not write it, and its target may also be a later update that was cancelled
		ReadState(szName, "target", szInstalled, charsmax(szInstalled));

		if (CompareVersions(szCurrent, szInstalled) > 0)
		{
			return false;
		}
	}

	GetLiveFile(szName, File_Plugin, szPath, charsmax(szPath));
	GetFileHash(szPath, szLive);

	// Without the hash from an older PluginUpdater it is only known whether the file has changed during this map
	if (IsAsLoaded(szName) && (!GetInstalledHash(szName, szCurrent, File_Plugin, szHash) || equali(szLive, szHash)))
	{
		return true;
	}

	log_amx("%s: the plugin was replaced by hand, nothing is restored", szName);
	return false;
}

// SHA-256 of a file from the last installed update. "target" may already be a later one
bool:GetInstalledHash(const szName[], const szInstalled[], const iFile, szHash[HASH_SIZE])
{
	new szTarget[VERSION_SIZE];

	ReadState(szName, "target", szTarget, charsmax(szTarget));
	ReadState(szName, fmt(equal(szTarget, szInstalled) ? "sha256_%s" : "installed_sha256_%s", FILE_KEYS[iFile]), szHash, charsmax(szHash));
	return szHash[0] != EOS;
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
		WriteState(szName, GetMark("blocked", szCurrent, szVersion), szVersion);
		SaveState();

		log_amx("%s: the update to %s is cancelled by %s", szName, szVersion, szCaller);
		Reply(id, "PU_CANCELLED", szName, szVersion);
		return;
	}

	ReadState(szName, "previous", szPrevious, charsmax(szPrevious));

	if (!szPrevious[0] || !IsBackupRight(szName, szCurrent) || !Restore(szName, szCurrent))
	{
		Reply(id, "PU_NO_BACKUP", szName);
		return;
	}

	WriteState(szName, "stage", STAGE_NONE);
	WriteState(szName, GetMark("blocked", szPrevious, szCurrent), szCurrent);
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
	new aOffer[Offer];

	GetOffer(szName, szCurrent, aOffer);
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

	// Both may be there, the regular one goes first
	if (aOffer[Offer_Regular][0])
	{
		copy(szVersion, charsmax(szVersion), aOffer[Offer_Regular]);
	}
	else if (aOffer[Offer_Major][0])
	{
		copy(szVersion, charsmax(szVersion), aOffer[Offer_Major]);
	}

	new bool:bOffered = aOffer[Offer_Regular][0] || aOffer[Offer_Major][0];

	if (bOffered && IsMarked(szName, "failed", szVersion))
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

	if (!bOffered)
	{
		copy(szKey, iKeySize, "PU_LATEST");
		return false;
	}

	copy(szKey, iKeySize, aOffer[Offer_Regular][0] ? "PU_AVAILABLE" : "PU_MAJOR");

	// Whoever has rolled the version back knows about it
	return !IsMarked(szName, "blocked", szVersion);
}

// Finds the major version that can be installed now, whatever GetStatus() says about the plugin.
// The admins do not need it while there is a regular one, unless one of the two was rejected
bool:GetMajorStatus(const szName[], const szCurrent[], szKey[], const iKeySize, szVersion[VERSION_SIZE], &bool:bTell = false)
{
	new aOffer[Offer], szTarget[VERSION_SIZE];

	GetOffer(szName, szCurrent, aOffer);
	copy(szVersion, charsmax(szVersion), aOffer[Offer_Major]);

	if (!szVersion[0] || IsExcluded(szName) || ReadStateNumber("unknown_format", szName))
	{
		return false;
	}

	ReadState(szName, "target", szTarget, charsmax(szTarget));

	if (IsUpdateReady(szName, szCurrent) && IsMajorUpdate(szCurrent, szTarget))
	{
		return false;
	}

	new bool:bFailed = IsMarked(szName, "failed", szVersion);
	copy(szKey, iKeySize, bFailed ? "PU_NOT_STARTED" : "PU_MAJOR");
	bTell = bFailed || (IsMarked(szName, "blocked", aOffer[Offer_Regular]) && !IsMarked(szName, "blocked", szVersion));
	return true;
}

ReportToChat(const id)
{
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], szKey[32], szMajor[VERSION_SIZE], bool:bTell;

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

		if (GetMajorStatus(szName, szCurrent, szKey, charsmax(szKey), szMajor, bTell) && bTell && !equal(szMajor, szVersion))
		{
			s32_print(id, "%l", szKey, szName, szMajor);
		}
	}
}

PrintList(const id)
{
	new szName[NAME_SIZE], szCurrent[VERSION_SIZE], szVersion[VERSION_SIZE], szKey[32], szMajor[VERSION_SIZE], szUrl[256];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		if (!GetOwnPlugin(i, szName, szCurrent))
		{
			continue;
		}

		GetStatus(szName, szCurrent, szKey, charsmax(szKey), szVersion);
		console_print(id, "%s %s: %L", szName, szCurrent, id, szKey, szName, szVersion);

		if (!GetMajorStatus(szName, szCurrent, szKey, charsmax(szKey), szMajor))
		{
			continue;
		}

		if (!equal(szMajor, szVersion))
		{
			console_print(id, "%s %s: %L", szName, szCurrent, id, szKey, szName, szMajor);
		}

		GetRepositoryUrl(szName, szUrl, charsmax(szUrl));
		console_print(id, "  %s/releases", szUrl);
		console_print(id, "  %L", id, "PU_CONFIRM");
		console_print(id, "  amx_plugin_updater install %s %s", szName, szMajor);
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

	if (!equal(szAuthor, PLUGIN_AUTHOR) || !GetFileName(szFile, szName) || !ParseVersion(szVersion, iVersion))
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

// Removes ".amxx" from the name of the file
bool:GetFileName(const szFile[], szName[NAME_SIZE])
{
	new iLength = strlen(szFile) - strlen(".amxx");

	if (iLength <= 0 || iLength >= NAME_SIZE || !equal(szFile[iLength], ".amxx"))
	{
		return false;
	}

	copy(szName, iLength, szFile);
	return IsPluginName(szName);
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

CopyNewer(szVersion[], const szOther[])
{
	if (!szVersion[0] || CompareVersions(szOther, szVersion) > 0)
	{
		copy(szVersion, VERSION_SIZE - 1, szOther);
	}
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

// Returns false if the file is missing or somebody is still writing it, hash_file() would stop the plugin there
bool:GetFileHash(const szPath[], szHash[HASH_SIZE])
{
	new iFile = fopen(szPath, "rb");
	szHash[0] = EOS;

	if (!iFile)
	{
		return false;
	}

	fclose(iFile);
	hash_file(szPath, Hash_Sha256, szHash, charsmax(szHash));
	return szHash[0] != EOS;
}

// The authors are not known yet, so this includes the plugins of other people
RememberPlugins()
{
	new szName[NAME_SIZE], szFile[PLATFORM_MAX_PATH];

	for (new i, iCount = get_pluginsnum(); i < iCount; i++)
	{
		get_plugin(i, szFile, charsmax(szFile));

		if (GetFileName(szFile, szName))
		{
			RememberPlugin(szName);
		}
	}
}

RememberPlugin(const szName[])
{
	new szPath[PLATFORM_MAX_PATH], szHash[HASH_SIZE];

	GetLiveFile(szName, File_Plugin, szPath, charsmax(szPath));
	GetFileHash(szPath, szHash);
	TrieSetString(g_tLoaded, szName, szHash);
}

bool:IsAsLoaded(const szName[])
{
	new szPath[PLATFORM_MAX_PATH], szLoaded[HASH_SIZE], szHash[HASH_SIZE];

	GetLiveFile(szName, File_Plugin, szPath, charsmax(szPath));
	TrieGetString(g_tLoaded, szName, szLoaded, charsmax(szLoaded));
	return GetFileHash(szPath, szHash) && equal(szHash, szLoaded);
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
