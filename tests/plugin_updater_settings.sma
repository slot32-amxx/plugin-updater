// Goes through the combinations of the settings and compares each with what the README and tests/MODES.md promise.
// The source of the updater is compiled into this test. Requests, commands, versions of plugins and messages are
// replaced here, so thousands of checks need neither a network nor a map change. Nothing else differs from the release.
// Replaces the updater in the scenario settings_together of run_scenarios.py and stops the server
#include <amxmodx>
#include <amxmisc>
#include <fakemeta>
#include <json>
#include <easy_http>

new const SAMPLE[] = "pu_sample";
new const RESULTS[] = "settings.txt";
const MAX_REQUESTS = 16;

// The sample may pretend to have another version
new g_szSampleVersion[32];

// The latest release of one plugin, the others have none. An empty version means no release either
new g_szReleased[32], g_szRelease[32];
new bool:g_bOffline;

new g_iQueued, g_iManifests, g_iDownloads;
new g_szUrls[MAX_REQUESTS][256], g_iUserData[MAX_REQUESTS][64], g_iNewData[64];
new g_szArguments[3][32];
new g_szConsole[2048], g_szChat[1024];

stock FakePlugin(iPlugin, szFile[] = "", iFileSize = 0, szTitle[] = "", iTitleSize = 0, version[] = "", len3 = 0, author[] = "", len4 = 0, status[] = "", len5 = 0)
{
	new szName[64];
	new iResult = get_plugin(iPlugin, szName, charsmax(szName), szTitle, iTitleSize, version, len3, author, len4, status, len5);
	copy(szFile, iFileSize, szName);

	if (len3 && equal(szName, "pu_sample.amxx"))
	{
		copy(version, len3, g_szSampleVersion);
	}

	return iResult;
}

stock FakeArgument(const iArgument, szText[], const iSize)
{
	return copy(szText, iSize, g_szArguments[iArgument]);
}

stock EzHttpOptions:FakeOptions()
{
	return EzHttpOptions:0;
}

stock FakeOption(const EzHttpOptions:iOptions, any:...)
{
	#pragma unused iOptions
}

stock FakeSetData(const EzHttpOptions:iOptions, const iData[], const iSize)
{
	#pragma unused iOptions
	for (new i; i < iSize; i++)
	{
		g_iNewData[i] = iData[i];
	}
}

stock FakeGet(const szUrl[], const szHandler[], const EzHttpOptions:iOptions)
{
	#pragma unused szHandler, iOptions
	copy(g_szUrls[g_iQueued], charsmax(g_szUrls[]), szUrl);
	g_iUserData[g_iQueued] = g_iNewData;
	g_iQueued++;

	if (IsReleased(szUrl))
	{
		if (contain(szUrl, "/manifest.json") != -1)
		{
			g_iManifests++;
		}
		else if (contain(szUrl, fmt("/download/v%s/", g_szRelease)) != -1)
		{
			g_iDownloads++;
		}
	}
}

stock bool:IsReleased(const szUrl[])
{
	return contain(szUrl, equal(g_szReleased, SAMPLE) ? "/pu-sample/" : "/plugin-updater/") != -1;
}

stock FakeGetData(const EzHttpRequest:iRequest, iData[33])
{
	for (new i; i < sizeof(iData); i++)
	{
		iData[i] = g_iUserData[_:iRequest][i];
	}
}

stock EzHttpErrorCode:FakeError(const EzHttpRequest:iRequest)
{
	#pragma unused iRequest
	return g_bOffline ? EZH_CONNECTION_FAILURE : EZH_OK;
}

stock FakeErrorText(const EzHttpRequest:iRequest, szText[], const iSize)
{
	#pragma unused iRequest
	copy(szText, iSize, "offline");
}

stock FakeHttpCode(const EzHttpRequest:iRequest)
{
	return IsReleased(g_szUrls[_:iRequest]) && g_szRelease[0] ? 200 : 404;
}

// Both files of a release contain just their name and the word "new"
stock GetNewText(const szExtension[], szText[], const iSize)
{
	formatex(szText, iSize, "new %s.%s", g_szReleased, szExtension);
}

stock FakeBody(const EzHttpRequest:iRequest, szBody[], const iSize)
{
	#pragma unused iRequest
	new szPlugin[64], szLang[64], szPluginHash[65], szLangHash[65];
	GetNewText("amxx", szPlugin, charsmax(szPlugin));
	GetNewText("txt", szLang, charsmax(szLang));
	hash_string(szPlugin, Hash_Sha256, szPluginHash, charsmax(szPluginHash));
	hash_string(szLang, Hash_Sha256, szLangHash, charsmax(szLangHash));

	formatex(szBody, iSize, "{^"schema^":1,^"plugin^":^"%s^",^"version^":^"%s^",^"files^":[", g_szReleased, g_szRelease);
	format(szBody, iSize, "%s{^"path^":^"plugins/%s.amxx^",^"asset^":^"%s.amxx^",^"size^":%d,^"sha256^":^"%s^"},", szBody, g_szReleased, g_szReleased, strlen(szPlugin), szPluginHash);
	format(szBody, iSize, "%s{^"path^":^"data/lang/%s.txt^",^"asset^":^"%s.txt^",^"size^":%d,^"sha256^":^"%s^"}]}", szBody, g_szReleased, g_szReleased, strlen(szLang), szLangHash);
}

stock FakeSave(const EzHttpRequest:iRequest, const szPath[])
{
	new szText[64];
	GetNewText(contain(g_szUrls[_:iRequest], ".amxx") != -1 ? "amxx" : "txt", szText, charsmax(szText));
	WriteText(szPath, szText);
}

stock WriteText(const szPath[], const szText[])
{
	new iFile = fopen(szPath, "wb");
	fputs(iFile, szText);
	fclose(iFile);
}

stock CatchConsole(const id, const szFormat[], any:...)
{
	#pragma unused id
	new szText[256];
	vformat(szText, charsmax(szText), szFormat, 3);
	add(g_szConsole, charsmax(g_szConsole), szText);
	add(g_szConsole, charsmax(g_szConsole), "^n");
}

stock CatchChat(const id, const iSender, const szFormat[], any:...)
{
	#pragma unused id, iSender
	new szText[256];
	vformat(szText, charsmax(szText), szFormat, 4);
	add(g_szChat, charsmax(g_szChat), szText);
	add(g_szChat, charsmax(g_szChat), "^n");
}

stock CatchLog(const szFormat[], any:...)
{
	new szText[256];
	vformat(szText, charsmax(szText), szFormat, 2);

	if (contain(szText, "cannot") != -1 || contain(szText, "wrong") != -1 || contain(szText, "not valid") != -1)
	{
		Check(false, "%s", szText);
	}
}

stock Check(const bool:bPassed, const szName[], any:...)
{
	new szText[384];
	vformat(szText, charsmax(szText), szName, 3);
	write_file(RESULTS, fmt("%s %s", bPassed ? "PASS" : "FAIL", szText));
}

// The test calls the timers itself
#define PU_BASE_URL "test:/"
#define PU_TIMER 1000.0
#define PU_GREETING_DELAY 1000.0

#define get_plugin FakePlugin
#define read_argv FakeArgument
#define ezhttp_create_options FakeOptions
#define ezhttp_option_set_user_agent FakeOption
#define ezhttp_option_set_connect_timeout FakeOption
#define ezhttp_option_set_timeout FakeOption
#define ezhttp_option_set_user_data FakeSetData
#define ezhttp_get FakeGet
#define ezhttp_get_user_data FakeGetData
#define ezhttp_get_error_code FakeError
#define ezhttp_get_error_message FakeErrorText
#define ezhttp_get_http_code FakeHttpCode
#define ezhttp_get_data FakeBody
#define ezhttp_save_data_to_file FakeSave
#define is_user_bot(%1) (!is_user_connected(%1))
#define client_print_color CatchChat
#define console_print CatchConsole
#define log_amx CatchLog
#define OnConfigsExecuted StartUpdater

// ci/build.sh adds the directory of the plugin to the include paths
#include "plugin_updater.sma"

#undef OnConfigsExecuted

const PER_FRAME = 40;
const HOUR = 3600;

enum
{
	Start_Timer,
	Start_Check,
	Start_All,
	Start_Name,
	Start_Count
};

new const STARTS[Start_Count][] = { "timer", "check", "install all", "install <name>" };

// What had happened to version 1 of these RELEASES before the check
enum
{
	Before_Nothing,
	Before_RolledBack,
	Before_Automatic,
	Before_Command,
	Before_Count
};

new const BEFORE[Before_Count][] = { "nothing before", "rolled back before", "downloaded automatically before", "downloaded by the command before" };

enum
{
	Release_None,
	Release_Older,
	Release_Same,
	Release_First,
	Release_Second,
	Release_Major,
	Release_Count
};

new g_szReleases[Release_Count][32];
new g_iCase, g_iWrong;
new g_iBot;

public OnConfigsExecuted()
{
	copy(g_szSampleVersion, charsmax(g_szSampleVersion), "1.0.0");
	StartUpdater();
	set_task(1.0, "TestStart");
}

public TestStart()
{
	g_iBot = CreateBot();
	TestAccess();
	TestInterval();
	TestNextCheck();
	TestDownloads();
}

// ---- Who sees the messages and may use the command

TestAccess()
{
	new const ACCESS[][] = { "l", "bl", "", "0" };
	new const FLAGS[][] = { "z", "l", "b", "abcdefghijkmnopqrstu" }; // the last one is everything but "l"
	new iWrong, iTotal;
	Forget();
	SetSettings(0, "");
	Publish(SAMPLE, "1.1.0");

	for (new iAccess; iAccess < sizeof(ACCESS); iAccess++)
	{
		for (new iFlags; iFlags < sizeof(FLAGS); iFlags++)
		{
			set_cvar_string("pu_access", ACCESS[iAccess]);
			remove_user_flags(g_iBot);
			set_user_flags(g_iBot, read_flags(FLAGS[iFlags]));

			// "l" and "b" are the only flags in the setting
			new bool:bAllowed = iAccess < 2 && (iFlags == 1 || (iAccess == 1 && iFlags >= 2));

			CheckByTimer();
			new bool:bChecked = g_iManifests == 1; // whoever may see the result
			new bool:bReport = contain(g_szChat, "pu_sample 1.1.0 is available") != -1;
			ForgetMessages();
			OnGreeting(g_iBot);
			new bool:bGreeting = contain(g_szChat, "pu_sample 1.1.0 is available") != -1;
			Run(g_iBot, "list");
			new bool:bCommand = contain(g_szConsole, "pu_sample 1.0.0: ") != -1;
			new bool:bRefused = contain(g_szConsole, fmt("%L", g_iBot, "NO_ACC_COM")) != -1;
			Run(0, "list");
			new bool:bConsole = contain(g_szConsole, "pu_sample 1.0.0: ") != -1;
			iTotal++;

			if (!bChecked || bReport != bAllowed || bGreeting != bAllowed || bCommand != bAllowed || bRefused == bAllowed || !bConsole)
			{
				iWrong++;
				Check(false, "pu_access ^"%s^", admin with ^"%s^": report %d, message after joining %d, command %d, console of the server %d", ACCESS[iAccess], FLAGS[iFlags], bReport, bGreeting, bCommand, bConsole);
			}
		}
	}

	set_cvar_string("pu_access", "l");
	remove_user_flags(g_iBot);
	set_user_flags(g_iBot, read_flags("l"));
	Check(!iWrong, "%d combinations of pu_access and the flags of an admin (%d wrong)", iTotal, iWrong);
}

// ---- When the updater checks by itself

TestInterval()
{
	new const INTERVALS[] = { 0, 1, 24, -5 };
	new const PASSED[] = { 60, HOUR - 60, HOUR + 60, 23 * HOUR, 24 * HOUR + 60, 1000000000, -HOUR }; // the last one: the clock was moved back
	new iWrong, iTotal;
	Forget();
	SetSettings(0, "");
	Publish("", "");

	for (new i; i < sizeof(INTERVALS); i++)
	{
		for (new j; j < sizeof(PASSED); j++)
		{
			for (new iBusy; iBusy < 2; iBusy++)
			{
				set_cvar_num("pu_check_interval", INTERVALS[i]);
				new bool:bExpected = INTERVALS[i] > 0 && !iBusy && (PASSED[j] < 0 || PASSED[j] >= INTERVALS[i] * HOUR);
				g_bChecking = bool:iBusy;
				new bool:bStarts = IsCheckDue(PASSED[j]);
				g_bChecking = false;
				iTotal++;

				if (bStarts != bExpected)
				{
					iWrong++;
					Check(false, "pu_check_interval %d, %d seconds after the last check%s: %s", INTERVALS[i], PASSED[j], iBusy ? " and during another one" : "", bStarts ? "checks" : "does not check");
				}
			}
		}
	}

	Check(!iWrong, "%d combinations of pu_check_interval and the time of the last check (%d wrong)", iTotal, iWrong);
}

// How a check moves the next automatic one: a failed one is repeated in an hour, "install <name>" does not count
TestNextCheck()
{
	new const INTERVALS[] = { 0, 1, 24 };
	new const PASSED[] = { HOUR / 2, HOUR - 60, HOUR + 60, 23 * HOUR, 24 * HOUR + 60 };
	new iWrong, iTotal;
	Forget();
	SetSettings(0, "");

	for (new i; i < sizeof(INTERVALS); i++)
	{
		for (new iStart; iStart < Start_Count; iStart++)
		{
			for (new iResult; iResult < 3; iResult++)
			{
				for (new j; j < sizeof(PASSED); j++)
				{
					if (iStart == Start_Timer && !INTERVALS[i])
					{
						continue;
					}

					set_cvar_num("pu_check_interval", INTERVALS[i]);
					Publish(SAMPLE, iResult == 1 ? "" : "1.1.0");
					g_bOffline = iResult == 2;

					// The check before this one was half an hour ago
					WriteStateNumber("last_check", iStart == Start_Timer ? 0 : get_systime() - HOUR / 2);
					StartFrom(iStart, SAMPLE);
					g_bOffline = false;

					new iWait = (iResult == 2 && iStart != Start_Name) ? HOUR : INTERVALS[i] * HOUR;
					new iPassed = PASSED[j] + (iStart == Start_Name ? HOUR / 2 : 0);
					new bool:bExpected = INTERVALS[i] && iPassed >= iWait;
					new bool:bStarts = IsCheckDue(get_systime() - ReadStateNumber("last_check") + PASSED[j]);
					iTotal++;

					if (bStarts != bExpected)
					{
						iWrong++;
						Check(false, "pu_check_interval %d, %s, %s, then %d seconds: %s", INTERVALS[i], STARTS[iStart], iResult == 2 ? "no connection" : iResult ? "no release" : "good answer", PASSED[j], bStarts ? "checks" : "does not check");
					}
				}
			}
		}
	}

	set_cvar_num("pu_check_interval", 24);
	Check(!iWrong, "%d combinations of pu_check_interval and the result of the last check (%d wrong)", iTotal, iWrong);
}

bool:IsCheckDue(const iPassed)
{
	new iBefore = ReadStateNumber("last_check");
	WriteStateNumber("last_check", get_systime() - iPassed);
	new bool:bBusy = g_bChecking;
	OnTimer();
	new bool:bStarts = !bBusy && g_bChecking;

	if (bStarts)
	{
		Deliver();
	}

	WriteStateNumber("last_check", iBefore);
	return bStarts;
}

// ---- What is downloaded and what will be installed

public TestDownloads()
{
	new iTotal = 2 * 3 * 2 * Start_Count * Release_Count * Before_Count;

	for (new i; i < PER_FRAME && g_iCase < iTotal; i++)
	{
		TestDownload(g_iCase++);
	}

	if (g_iCase < iTotal)
	{
		set_task(0.1, "TestDownloads");
		return;
	}

	Check(!g_iWrong, "%d combinations for a check: pu_auto_install, pu_exclude, who started it, the release and what had happened to it (%d wrong)", iTotal, g_iWrong);
	TestMapEnd();
}

TestDownload(iCase)
{
	new iItself = Next(iCase, 2), iExclude = Next(iCase, 3), iAuto = Next(iCase, 2), iStart = Next(iCase, Start_Count);
	new iRelease = Next(iCase, Release_Count), iBefore = Next(iCase, Before_Count);
	new szName[32], szCurrent[32], szExclude[64];
	copy(szName, charsmax(szName), iItself ? "plugin_updater" : SAMPLE);
	copy(szCurrent, charsmax(szCurrent), iItself ? PLUGIN_VERSION : g_szSampleVersion);
	FillReleases(szCurrent);
	Prepare(szName, iBefore);

	switch (iExclude)
	{
		case 1: copy(szExclude, charsmax(szExclude), "other  another.amxx");
		case 2: copy(szExclude, charsmax(szExclude), iItself ? "other Plugin_Updater.amxx" : "other  PU_Sample");
	}

	SetSettings(iAuto, szExclude);
	Publish(szName, g_szReleases[iRelease]);
	StartFrom(iStart, szName);

	// What the README promises
	new bool:bExcluded = iExclude == 2;
	new bool:bByCommand = iStart >= Start_All;
	new bool:bAllowed;

	switch (iStart)
	{
		case Start_Name: bAllowed = true;
		case Start_All: bAllowed = !(iBefore == Before_RolledBack && iRelease == Release_First);
		default: bAllowed = iAuto && !iItself && !(iBefore == Before_RolledBack && iRelease == Release_First);
	}

	new bool:bWanted = bAllowed && !bExcluded && (iRelease == Release_First || iRelease == Release_Second);

	// The updater never downloads itself automatically, so there is nothing yet
	new bool:bHere = iBefore == Before_Command || (iBefore == Before_Automatic && !iItself);
	new bool:bDownloads = bWanted && !(bHere && iRelease == Release_First);

	new bool:bPending = bHere || bDownloads;
	new bool:bAutomatic = iBefore == Before_Automatic;

	if (bWanted && (bDownloads || bByCommand))
	{
		bAutomatic = !bByCommand;
	}

	new bool:bInstalls = bPending && !bExcluded && (iAuto || !bAutomatic);
	new szVersion[32];
	copy(szVersion, charsmax(szVersion), bDownloads ? g_szReleases[iRelease] : g_szReleases[Release_First]);

	new iManifests = g_iManifests, iDownloads = g_iDownloads;
	new bool:bRefused = contain(g_szConsole, fmt("%L^n", LANG_SERVER, "PU_EXCLUDED")) == 0;
	new bool:bPromised = IsPromised(szName, szCurrent, szVersion);
	new bool:bOther = !bInstalls && contain(g_szConsole, "is downloaded") != -1;

	new bool:bRequests = iManifests == (bExcluded ? 0 : 1) && iDownloads == (bDownloads ? 2 : 0);
	new bool:bAnswer = bRefused == (bExcluded && iStart == Start_Name);

	if ((!bRequests || !bAnswer || bPromised != bInstalls || bOther) && ++g_iWrong <= 5)
	{
		Check(false, "%s, pu_auto_install %d, pu_exclude ^"%s^", %s, release ^"%s^", %s: %d requests instead of %d, %d files instead of %d, installation of %s promised %d instead of %d", szName, iAuto, szExclude,
			STARTS[iStart], g_szReleases[iRelease], BEFORE[iBefore], iManifests, bExcluded ? 0 : 1, iDownloads, bDownloads ? 2 : 0, szVersion, bPromised, bInstalls);
	}
}

// The list must promise an installation exactly when it is going to happen
bool:IsPromised(const szName[], const szCurrent[], const szVersion[])
{
	Run(0, "list");
	return contain(g_szConsole, fmt("%s %s: %L^n", szName, szCurrent, LANG_SERVER, "PU_DOWNLOADED", szName, szVersion)) != -1;
}

// ---- The settings may change between the download and the end of the map

TestMapEnd()
{
	new const INSTALLED[][] = { "1.0.0", "1.1.0", "2.0.0" };
	new const EXCLUDES[][] = { "", "other", "other pu_sample.amxx" };
	new iWrong, iTotal;

	for (new iCase; iCase < 2 * 2 * sizeof(INSTALLED) * sizeof(EXCLUDES); iCase++)
	{
		new iRest = iCase;
		new iAutomatic = Next(iRest, 2), iAuto = Next(iRest, 2), iInstalled = Next(iRest, sizeof(INSTALLED)), iExclude = Next(iRest, sizeof(EXCLUDES));

		FillReleases("1.0.0");
		Prepare(SAMPLE, iAutomatic ? Before_Automatic : Before_Command);
		WriteLive("old");
		SetSettings(iAuto, EXCLUDES[iExclude]);

		// Somebody has replaced the files by hand
		copy(g_szSampleVersion, charsmax(g_szSampleVersion), INSTALLED[iInstalled]);
		new bool:bExpected = (iAuto || !iAutomatic) && !iInstalled && iExclude != 2;
		new bool:bPromised = IsPromised(SAMPLE, INSTALLED[iInstalled], g_szReleases[Release_First]);
		InstallDownloaded();
		new bool:bInstalled = IsLive("new"), bool:bKept = IsLive("old");
		copy(g_szSampleVersion, charsmax(g_szSampleVersion), "1.0.0");
		iTotal++;

		if (bPromised != bExpected || bInstalled != bExpected || bKept == bExpected)
		{
			iWrong++;
			Check(false, "end of the map: 1.1.0 downloaded %s, pu_auto_install %d, pu_exclude ^"%s^", installed %s: promised %d, installed %d", iAutomatic ? "automatically" : "by the command",
				iAuto, EXCLUDES[iExclude], INSTALLED[iInstalled], bPromised, bInstalled);
		}
	}

	Check(!iWrong, "%d combinations at the end of the map: pu_auto_install, pu_exclude, who wanted the update and the installed version (%d wrong)", iTotal, iWrong);
	g_iCase = g_iWrong = 0;
	TestMessages();
}

WriteLive(const szText[])
{
	new szPath[PLATFORM_MAX_PATH];

	for (new iFile; iFile < File_Count; iFile++)
	{
		GetLiveFile(SAMPLE, iFile, szPath, charsmax(szPath));
		WriteText(szPath, fmt("%s %s.%s", szText, SAMPLE, FILE_EXTENSIONS[iFile]));
	}
}

// Both files have to be from the same version
bool:IsLive(const szText[])
{
	new szPath[PLATFORM_MAX_PATH], szLine[64], iLength, iFound;

	for (new iFile; iFile < File_Count; iFile++)
	{
		GetLiveFile(SAMPLE, iFile, szPath, charsmax(szPath));
		read_file(szPath, 0, szLine, charsmax(szLine), iLength);
		iFound += equal(szLine, fmt("%s %s.%s", szText, SAMPLE, FILE_EXTENSIONS[iFile])) ? 1 : 0;
	}

	return iFound == File_Count;
}

// ---- Which message describes the plugin, and whether the admins get it without asking

public TestMessages()
{
	new iTotal = 2 * 2 * 3 * 2 * 2 * 2 * 2 * 5;

	for (new i; i < PER_FRAME * 5 && g_iCase < iTotal; i++)
	{
		TestMessage(g_iCase++);
	}

	if (g_iCase < iTotal)
	{
		set_task(0.1, "TestMessages");
		return;
	}

	Check(!g_iWrong, "%d combinations for the message about a plugin (%d wrong)", iTotal, g_iWrong);
	Forget();
	write_file(RESULTS, "DONE");
	server_cmd("quit");
}

// These states come from crashes and rollbacks, so they are written directly
TestMessage(iCase)
{
	new iExcluded = Next(iCase, 2), iAuto = Next(iCase, 2), iPending = Next(iCase, 3), iUnknown = Next(iCase, 2);
	new iFailed = Next(iCase, 2), iRestored = Next(iCase, 2), iBlocked = Next(iCase, 2), iRelease = Next(iCase, 5);
	FillReleases("1.0.0");

	new szLatest[32];
	copy(szLatest, charsmax(szLatest), g_szReleases[iRelease == 4 ? Release_Major : iRelease]);

	Forget();
	SetSettings(iAuto, iExcluded ? SAMPLE : "");
	WriteState(SAMPLE, "latest", szLatest);
	WriteStateNumber("unknown_format", iUnknown, SAMPLE);
	WriteState(SAMPLE, "failed", iFailed ? szLatest : "");
	WriteState(SAMPLE, "blocked", iBlocked ? szLatest : "");

	if (iPending)
	{
		WriteState(SAMPLE, "stage", STAGE_DOWNLOADED);
		WriteState(SAMPLE, "target", "1.0.5");
		WriteState(SAMPLE, "automatic", iPending == 1 ? "1" : "");
	}

	if (iRestored)
	{
		TrieSetString(g_tRestored, SAMPLE, "1.0.0");
	}

	// The order from tests/MODES.md
	new bool:bNewer = iRelease == Release_First || iRelease == 4;
	new szKey[32], szVersion[32], bool:bTold;
	copy(szVersion, charsmax(szVersion), szLatest);

	if (iExcluded)
	{
		szKey = "PU_EXCLUDED";
	}
	else if (iUnknown)
	{
		szKey = "PU_OUTDATED";
		bTold = true;
	}
	else if (iPending == 2 || (iPending == 1 && iAuto))
	{
		szKey = "PU_DOWNLOADED";
		szVersion = "1.0.5";
		bTold = true;
	}
	else if (iFailed && bNewer)
	{
		szKey = "PU_NOT_STARTED";
		bTold = true;
	}
	else if (iRestored)
	{
		szKey = "PU_ROLLED_BACK";
		szVersion = "1.0.0";
	}
	else if (!szLatest[0])
	{
		szKey = "PU_UNKNOWN";
	}
	else if (!bNewer)
	{
		szKey = "PU_LATEST";
	}
	else
	{
		copy(szKey, charsmax(szKey), iRelease == 4 ? "PU_MAJOR" : "PU_AVAILABLE");
		bTold = !iBlocked;
	}

	Run(0, "list");
	OnGreeting(g_iBot);
	new szText[192];
	formatex(szText, charsmax(szText), "%L^n", LANG_SERVER, szKey, SAMPLE, szVersion);
	new bool:bList = contain(g_szConsole, fmt("%s 1.0.0: %s", SAMPLE, szText)) != -1;
	new bool:bChat = bTold ? contain(g_szChat, szText) != -1 : !g_szChat[0];

	if ((!bList || !bChat) && ++g_iWrong <= 5)
	{
		Check(false, "message: excluded %d, pu_auto_install %d, %s, unknown format %d, did not start %d, restored %d, rolled back %d, latest ^"%s^": %s is wrong in the %s", iExcluded, iAuto,
			!iPending ? "nothing downloaded" : iPending == 1 ? "downloaded automatically" : "downloaded by the command", iUnknown, iFailed, iRestored, iBlocked, szLatest, szKey, bList ? "chat" : "list");
	}
}

// ---- Steps

// Takes one digit of the number of the case
Next(&iCase, const iCount)
{
	new iDigit = iCase % iCount;
	iCase /= iCount;
	return iDigit;
}

FillReleases(const szCurrent[])
{
	new iVersion[3];
	ParseVersion(szCurrent, iVersion);
	copy(g_szReleases[Release_Older], charsmax(g_szReleases[]), "0.9.0");
	formatex(g_szReleases[Release_Same], charsmax(g_szReleases[]), "%d.%d.%d", iVersion[0], iVersion[1], iVersion[2]);
	formatex(g_szReleases[Release_First], charsmax(g_szReleases[]), "%d.%d.0", iVersion[0], iVersion[1] + 1);
	formatex(g_szReleases[Release_Second], charsmax(g_szReleases[]), "%d.%d.0", iVersion[0], iVersion[1] + 2);
	formatex(g_szReleases[Release_Major], charsmax(g_szReleases[]), "%d.0.0", iVersion[0] + 1);
}

// Uses the same commands as an admin
Prepare(const szName[], const iBefore)
{
	Forget();
	SetSettings(iBefore == Before_Automatic, "");
	Publish(szName, g_szReleases[Release_First]);

	switch (iBefore)
	{
		case Before_Automatic: StartFrom(Start_Timer, szName);
		case Before_Command: StartFrom(Start_Name, szName);
		case Before_RolledBack:
		{
			StartFrom(Start_Name, szName);
			Run(0, "rollback", szName);
		}
	}
}

StartFrom(const iStart, const szName[])
{
	switch (iStart)
	{
		case Start_Timer: CheckByTimer();
		case Start_Check: Run(0, "check");
		case Start_All: Run(0, "install", "all");
		case Start_Name: Run(0, "install", szName);
	}
}

CheckByTimer()
{
	ForgetMessages();
	WriteStateNumber("last_check", 0);
	OnTimer();
	Deliver();
}

Run(const id, const szAction[], const szName[] = "")
{
	ForgetMessages();
	copy(g_szArguments[1], charsmax(g_szArguments[]), szAction);
	copy(g_szArguments[2], charsmax(g_szArguments[]), szName);
	CmdUpdater(id);
	Deliver();
}

// An answer may lead to new requests
Deliver()
{
	for (new i; i < g_iQueued; i++)
	{
		OnResponse(EzHttpRequest:i);
	}

	g_iQueued = 0;
}

Publish(const szName[], const szVersion[])
{
	copy(g_szReleased, charsmax(g_szReleased), szName);
	copy(g_szRelease, charsmax(g_szRelease), szVersion);
}

SetSettings(const iAuto, const szExclude[])
{
	set_cvar_num("pu_auto_install", iAuto);
	set_cvar_string("pu_exclude", szExclude);
}

ForgetMessages()
{
	g_iManifests = g_iDownloads = 0;
	g_szConsole[0] = g_szChat[0] = EOS;
}

// The updater has just been installed
Forget()
{
	json_object_remove(g_jState, "plugins");
	TrieClear(g_tRestored);
	TrieClear(g_tUpdated);
	ForgetMessages();
}

CreateBot()
{
	new szReject[128];
	new id = engfunc(EngFunc_CreateFakeClient, "Admin");
	dllfunc(DLLFunc_ClientConnect, id, "Admin", "127.0.0.1", szReject);
	dllfunc(DLLFunc_ClientPutInServer, id);
	return id;
}
