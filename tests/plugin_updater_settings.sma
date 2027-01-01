// Goes through the combinations of the settings and compares each with what the README and tests/MODES.md promise.
// The source of the updater is compiled into this test. Requests, commands, versions of plugins and messages are
// replaced here, so thousands of checks need neither a network nor a map change. Nothing else differs from the release.
// Replaces the updater in the scenarios settings_* of run_scenarios.py and stops the server. The combinations are divided
// between them, settings_part.txt says which ones to check: "decisions", "itself" or "messages"
#include <amxmodx>
#include <amxmisc>
#include <fakemeta>
#include <json>
#include <easy_http>

new const SAMPLE[] = "pu_sample";
new const RESULTS[] = "settings.txt";
new const PART[] = "settings_part.txt";
const MAX_REQUESTS = 16;

// The sample may pretend to have another version
new g_szSampleVersion[32];

// The newest regular and major release of one plugin, the others have none. An empty version means no release either
new g_szReleased[32], g_szRelease[32], g_szMajor[32];
// Whether the releases are listed in versions.json
new bool:g_bListed = true;
new bool:g_bOffline;

new g_iQueued, g_iLists, g_iManifests, g_iDownloads;
new g_szUrls[MAX_REQUESTS][256], g_iUserData[MAX_REQUESTS][80], g_iNewData[80];
new g_szArguments[4][32];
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
		if (contain(szUrl, "/versions.json") != -1)
		{
			g_iLists++;
		}
		else if (contain(szUrl, "/manifest.json") != -1)
		{
			g_iManifests++;
		}
		else if (strlen(GetVersion(szUrl)))
		{
			g_iDownloads++;
		}
	}
}

// The version of the release in the address, empty if there is no such release
stock GetVersion(const szUrl[])
{
	new szVersion[32];

	if (contain(szUrl, "/latest/") != -1)
	{
		copy(szVersion, charsmax(szVersion), g_szMajor[0] ? g_szMajor : g_szRelease);
	}
	else if (g_szRelease[0] && contain(szUrl, fmt("/download/v%s/", g_szRelease)) != -1)
	{
		copy(szVersion, charsmax(szVersion), g_szRelease);
	}
	else if (g_szMajor[0] && contain(szUrl, fmt("/download/v%s/", g_szMajor)) != -1)
	{
		copy(szVersion, charsmax(szVersion), g_szMajor);
	}

	return szVersion;
}

stock bool:IsReleased(const szUrl[])
{
	return contain(szUrl, equal(g_szReleased, SAMPLE) ? "/pu-sample/" : "/plugin-updater/") != -1;
}

stock FakeGetData(const EzHttpRequest:iRequest, iData[65])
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
	if (!IsReleased(g_szUrls[_:iRequest]))
	{
		return 404;
	}

	if (contain(g_szUrls[_:iRequest], "/versions.json") != -1)
	{
		return g_bListed && (g_szRelease[0] || g_szMajor[0]) ? 200 : 404;
	}

	return strlen(GetVersion(g_szUrls[_:iRequest])) ? 200 : 404;
}

// Both files of a release contain just their name and the word "new"
stock GetNewText(const szExtension[], szText[], const iSize)
{
	formatex(szText, iSize, "new %s.%s", g_szReleased, szExtension);
}

stock FakeBody(const EzHttpRequest:iRequest, szBody[], const iSize)
{
	new szPlugin[64], szLang[64], szPluginHash[65], szLangHash[65];

	if (contain(g_szUrls[_:iRequest], "/versions.json") != -1)
	{
		formatex(szBody, iSize, "{^"schema^":1,^"plugin^":^"%s^",^"versions^":[", g_szReleased);
		format(szBody, iSize, g_szRelease[0] ? "%s^"%s^"" : "%s", szBody, g_szRelease);
		format(szBody, iSize, g_szMajor[0] ? "%s%s^"%s^"]}" : "%s]}", szBody, g_szRelease[0] ? "," : "", g_szMajor);
		return;
	}

	GetNewText("amxx", szPlugin, charsmax(szPlugin));
	GetNewText("txt", szLang, charsmax(szLang));
	hash_string(szPlugin, Hash_Sha256, szPluginHash, charsmax(szPluginHash));
	hash_string(szLang, Hash_Sha256, szLangHash, charsmax(szLangHash));

	formatex(szBody, iSize, "{^"schema^":1,^"plugin^":^"%s^",^"version^":^"%s^",^"files^":[", g_szReleased, GetVersion(g_szUrls[_:iRequest]));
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
	Start_Regular,
	Start_Major,
	Start_Count
};

new const STARTS[Start_Count][] = { "timer", "check", "install all", "install <name>", "install <name> 1.1.0", "install <name> 2.0.0" };

// What had happened to the releases First and Major before the check
enum
{
	Before_Nothing,
	Before_RolledBack,
	Before_BothRolledBack,
	Before_Automatic,
	Before_Command,
	Before_Confirmed,
	Before_Count
};

new const BEFORE[Before_Count][] = { "nothing before", "regular one rolled back before", "regular and major one rolled back before", "regular one downloaded automatically before",
	"regular one downloaded by the command before", "major one confirmed before" };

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

// What is published at the same time: the newest version with the same first number and a major one
new const PUBLISHED[][2] =
{
	{ Release_None, Release_None },
	{ Release_Older, Release_None },
	{ Release_Same, Release_None },
	{ Release_First, Release_None },
	{ Release_Second, Release_None },
	{ Release_Same, Release_Major },
	{ Release_First, Release_Major },
	{ Release_Second, Release_Major }
};

new g_szReleases[Release_Count][32];
new g_iCase, g_iWrong, g_iItself;
new g_iBot;

public OnConfigsExecuted()
{
	copy(g_szSampleVersion, charsmax(g_szSampleVersion), "1.0.0");
	StartUpdater();
	set_task(1.0, "TestStart");
}

public TestStart()
{
	new szPart[16], iLength;
	read_file(PART, 0, szPart, charsmax(szPart), iLength);
	g_iBot = CreateBot();
	remove_user_flags(g_iBot);
	set_user_flags(g_iBot, read_flags("l"));

	if (equal(szPart, "messages"))
	{
		TestMessages();
		return;
	}

	g_iItself = equal(szPart, "itself") ? 1 : 0;

	if (!g_iItself)
	{
		TestAccess();
		TestInterval();
		TestNextCheck();
		TestMapEnd();
	}

	TestDownloads();
}

Finish()
{
	Forget();
	write_file(RESULTS, "DONE");
	server_cmd("quit");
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
	FillReleases("1.0.0");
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

					new iWait = (iResult == 2 && iStart < Start_Name) ? HOUR : INTERVALS[i] * HOUR;
					new iPassed = PASSED[j] + (iStart >= Start_Name ? HOUR / 2 : 0);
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
	new iTotal = 2 * 3 * 2 * Start_Count * sizeof(PUBLISHED) * Before_Count;

	for (new i; i < PER_FRAME * 4 && g_iCase < iTotal; i++)
	{
		TestDownload(g_iCase++);
	}

	if (g_iCase < iTotal)
	{
		set_task(0.1, "TestDownloads");
		return;
	}

	Check(!g_iWrong, "%d combinations for a check: pu_auto_install, pu_exclude, who started it, the releases, versions.json and what had happened before (%d wrong)", iTotal, g_iWrong);
	Finish();
}

TestDownload(iCase)
{
	new iItself = g_iItself, iListed = Next(iCase, 2), iExclude = Next(iCase, 3), iAuto = Next(iCase, 2), iStart = Next(iCase, Start_Count);
	new iPublished = Next(iCase, sizeof(PUBLISHED)), iBefore = Next(iCase, Before_Count);
	new iRegular = PUBLISHED[iPublished][0], iMajor = PUBLISHED[iPublished][1];
	new szName[32], szCurrent[32], szExclude[64];
	copy(szName, charsmax(szName), iItself ? "plugin_updater" : SAMPLE);
	copy(szCurrent, charsmax(szCurrent), iItself ? PLUGIN_VERSION : g_szSampleVersion);
	g_bListed = bool:iListed;
	FillReleases(szCurrent);
	Prepare(szName, iBefore);

	switch (iExclude)
	{
		case 1: copy(szExclude, charsmax(szExclude), "other  another.amxx");
		case 2: copy(szExclude, charsmax(szExclude), iItself ? "other Plugin_Updater.amxx" : "other  PU_Sample");
	}

	SetSettings(iAuto, szExclude);
	Publish(szName, g_szReleases[iRegular], g_szReleases[iMajor]);
	StartFrom(iStart, szName);

	// What the README promises. Without the list a major version hides the regular one
	new bool:bExcluded = iExclude == 2;
	new bool:bByCommand = iStart >= Start_All;
	new iOffered = (iRegular >= Release_First && (iListed || !iMajor)) ? iRegular : Release_None;
	new iWanted;

	switch (iStart)
	{
		case Start_Regular: iWanted = iOffered == Release_First ? Release_First : Release_None;
		case Start_Major: iWanted = iMajor;
		default: iWanted = iOffered;
	}

	new bool:bRejected = iWanted == Release_First && (iBefore == Before_RolledBack || iBefore == Before_BothRolledBack);
	new bool:bAllowed = iWanted && !bExcluded && (iStart >= Start_Name || (!bRejected && (iStart == Start_All || (iAuto && !iItself))));

	// The updater never downloads itself automatically, so there is nothing yet
	new iHere;

	switch (iBefore)
	{
		case Before_Automatic: iHere = iItself ? Release_None : Release_First;
		case Before_Command: iHere = Release_First;
		case Before_Confirmed: iHere = Release_Major;
	}

	new bool:bAutomatic = iBefore == Before_Automatic;

	// A confirmed major version waits for the end of the map, only a number replaces it.
	// A regular one that was requested by the command is replaced only by another command
	new bool:bKept = (iHere == Release_Major && iStart < Start_Regular) || (iHere == Release_First && !bAutomatic && !bByCommand);
	new bool:bDownloads = bAllowed && iWanted != iHere && !bKept;

	if (bDownloads || (bAllowed && iWanted == iHere && bByCommand))
	{
		iHere = iWanted;
		bAutomatic = !bByCommand;
	}

	new bool:bInstalls = iHere && !bExcluded && (iAuto || !bAutomatic);
	new szVersion[32];
	copy(szVersion, charsmax(szVersion), g_szReleases[iHere ? iHere : Release_First]);

	new bool:bKnown = iListed && iPublished;
	new iExpected = bExcluded ? 0 : bKnown ? (iWanted ? 1 : 0) : 1;
	new iLists = g_iLists, iManifests = g_iManifests, iDownloads = g_iDownloads;
	new bool:bRefused = contain(g_szConsole, fmt("%L^n", LANG_SERVER, "PU_EXCLUDED")) == 0;
	new bool:bPromised = IsPromised(szName, szCurrent, szVersion);
	new bool:bOther = !bInstalls && contain(g_szConsole, "is downloaded") != -1;

	new bool:bRequests = iLists == (bExcluded ? 0 : 1) && iManifests == iExpected && iDownloads == (bDownloads ? 2 : 0);
	new bool:bAnswer = bRefused == (bExcluded && iStart >= Start_Name);

	if ((!bRequests || !bAnswer || bPromised != bInstalls || bOther) && ++g_iWrong <= 5)
	{
		Check(false, "%s, pu_auto_install %d, pu_exclude ^"%s^", %s, releases ^"%s^" and ^"%s^", %s, %s: %d manifests instead of %d, %d files instead of %d, installation of %s promised %d instead of %d", szName, iAuto, szExclude,
			STARTS[iStart], g_szReleases[iRegular], g_szReleases[iMajor], iListed ? "listed" : "not listed", BEFORE[iBefore], iManifests, iExpected, iDownloads, bDownloads ? 2 : 0, szVersion, bPromised, bInstalls);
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
	new const WAITS[] = { Before_Command, Before_Automatic, Before_Confirmed };
	new iWrong, iTotal;
	g_bListed = true;

	for (new iCase; iCase < sizeof(WAITS) * 2 * sizeof(INSTALLED) * sizeof(EXCLUDES) * 2; iCase++)
	{
		new iRest = iCase;
		new iBefore = WAITS[Next(iRest, sizeof(WAITS))], iAuto = Next(iRest, 2), iInstalled = Next(iRest, sizeof(INSTALLED)), iExclude = Next(iRest, sizeof(EXCLUDES)), iUploaded = Next(iRest, 2);

		FillReleases("1.0.0");
		Prepare(SAMPLE, iBefore);
		new iTarget = iBefore == Before_Confirmed ? Release_Major : Release_First;
		WriteLive(iUploaded ? "loaded" : "old");
		RememberPlugin(SAMPLE);
		SetSettings(iAuto, EXCLUDES[iExclude]);

		// Somebody has replaced the files by hand: before the map, and in half of the cases once more after its start
		if (iUploaded)
		{
			WriteLive("old");
		}

		copy(g_szSampleVersion, charsmax(g_szSampleVersion), INSTALLED[iInstalled]);
		new bool:bExpected = (iAuto || iBefore != Before_Automatic) && iInstalled < (iTarget == Release_Major ? 2 : 1) && iExclude != 2 && !iUploaded;
		new bool:bPromised = IsPromised(SAMPLE, INSTALLED[iInstalled], g_szReleases[iTarget]);
		InstallDownloaded();
		new bool:bInstalled = IsLive("new"), bool:bKept = IsLive("old");
		copy(g_szSampleVersion, charsmax(g_szSampleVersion), "1.0.0");
		RememberPlugin(SAMPLE); // the next map loads whatever is in place
		iTotal++;

		if (bPromised != bExpected || bInstalled != bExpected || bKept == bExpected)
		{
			iWrong++;
			Check(false, "end of the map: %s, pu_auto_install %d, pu_exclude ^"%s^", installed %s%s: promised %d, installed %d", BEFORE[iBefore],
				iAuto, EXCLUDES[iExclude], INSTALLED[iInstalled], iUploaded ? ", replaced during the map" : "", bPromised, bInstalled);
		}
	}

	Check(!iWrong, "%d combinations at the end of the map: pu_auto_install, pu_exclude, who wanted the update, the installed version and an upload (%d wrong)", iTotal, iWrong);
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
	new iTotal = 2 * 2 * 4 * 2 * 2 * 4 * 4 * 4 * 2 * 2;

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
	Finish();
}

// These states come from crashes and rollbacks, so they are written directly
TestMessage(iCase)
{
	new iExcluded = Next(iCase, 2), iAuto = Next(iCase, 2), iPending = Next(iCase, 4), iUnknown = Next(iCase, 2), iRestored = Next(iCase, 2);
	new iFailed = Next(iCase, 4), iBlocked = Next(iCase, 4); // 1 the regular version, 2 the major one, 3 both
	new iRegular = Next(iCase, 4), iMajor = Next(iCase, 2), iOldState = Next(iCase, 2);
	new const PENDING[][] = { "", "1.0.5", "1.0.5", "2.0.0" };
	FillReleases("1.0.0");

	new szRegular[32], szMajor[32], szLatest[32];
	copy(szRegular, charsmax(szRegular), g_szReleases[iRegular]);
	copy(szMajor, charsmax(szMajor), g_szReleases[iMajor ? Release_Major : Release_None]);
	copy(szLatest, charsmax(szLatest), iMajor ? szMajor : szRegular);

	Forget();
	SetSettings(iAuto, iExcluded ? SAMPLE : "");
	WriteState(SAMPLE, "latest", szLatest);
	WriteStateNumber("unknown_format", iUnknown, SAMPLE);
	WriteState(SAMPLE, "failed", (iFailed & 1) ? szRegular : "");
	WriteState(SAMPLE, "failed_major", (iFailed & 2) ? szMajor : "");
	WriteState(SAMPLE, "blocked", (iBlocked & 1) ? szRegular : "");
	WriteState(SAMPLE, "blocked_major", (iBlocked & 2) ? szMajor : "");

	// PluginUpdater 1.0 knew only the latest release
	if (!iOldState)
	{
		WriteState(SAMPLE, "regular", szRegular);
	}

	if (iPending)
	{
		WriteState(SAMPLE, "stage", STAGE_DOWNLOADED);
		WriteState(SAMPLE, "target", PENDING[iPending]);
		WriteState(SAMPLE, "automatic", iPending == 1 ? "1" : "");
	}

	if (iRestored)
	{
		TrieSetString(g_tRestored, SAMPLE, "1.0.0");
	}

	// The order from tests/MODES.md
	new bool:bRegular = iRegular == Release_First && !(iOldState && iMajor);
	new bool:bFailed = bRegular ? (iFailed & 1) != 0 : iMajor && (iFailed & 2);
	new szKey[32], szVersion[32], bool:bTold;
	copy(szVersion, charsmax(szVersion), bRegular ? szRegular : szLatest);

	if (iExcluded)
	{
		szKey = "PU_EXCLUDED";
	}
	else if (iUnknown)
	{
		szKey = "PU_OUTDATED";
		bTold = true;
	}
	else if (iPending >= 2 || (iPending == 1 && iAuto))
	{
		szKey = "PU_DOWNLOADED";
		copy(szVersion, charsmax(szVersion), PENDING[iPending]);
		bTold = true;
	}
	else if (bFailed)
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
	else if (!bRegular && !iMajor)
	{
		szKey = "PU_LATEST";
	}
	else
	{
		copy(szKey, charsmax(szKey), bRegular ? "PU_AVAILABLE" : "PU_MAJOR");
		bTold = !(iBlocked & (bRegular ? 1 : 2));
	}

	// The list always shows how to install a major version. The chat mentions it next to a regular one if one of them was rejected
	new bool:bOffered = iMajor && !iExcluded && !iUnknown && iPending != 3;
	new bool:bSecond = bOffered && !equal(szVersion, szMajor);
	new bool:bWarned = bSecond && ((iFailed & 2) || (bRegular && iBlocked == 1));

	Run(0, "list");
	OnGreeting(g_iBot);
	new szText[192], szSecond[192], iLines;
	formatex(szText, charsmax(szText), "%L^n", LANG_SERVER, szKey, SAMPLE, szVersion);
	formatex(szSecond, charsmax(szSecond), "%L^n", LANG_SERVER, (iFailed & 2) ? "PU_NOT_STARTED" : "PU_MAJOR", SAMPLE, szMajor);

	for (new i; g_szChat[i]; i++)
	{
		iLines += g_szChat[i] == '^n' ? 1 : 0;
	}

	new bool:bList = contain(g_szConsole, fmt("%s 1.0.0: %s", SAMPLE, szText)) != -1
		&& (!bSecond || contain(g_szConsole, fmt("%s 1.0.0: %s", SAMPLE, szSecond)) != -1)
		&& (contain(g_szConsole, fmt("  amx_plugin_updater install %s 2.0.0^n", SAMPLE)) != -1) == bOffered;
	new bool:bChat = iLines == _:bTold + _:bWarned && (!bTold || contain(g_szChat, szText) != -1) && (!bWarned || contain(g_szChat, szSecond) != -1);

	if ((!bList || !bChat) && ++g_iWrong <= 5)
	{
		Check(false, "message: excluded %d, pu_auto_install %d, downloaded ^"%s^"%s, unknown format %d, did not start %d, restored %d, rolled back %d, regular ^"%s^", major ^"%s^", old state %d: %s is wrong in the %s", iExcluded, iAuto,
			PENDING[iPending], iPending == 1 ? " automatically" : "", iUnknown, iFailed, iRestored, iBlocked, szRegular, szMajor, iOldState, szKey, bList ? "chat" : "list");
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
		case Before_RolledBack, Before_BothRolledBack:
		{
			StartFrom(Start_Name, szName);
			Run(0, "rollback", szName);
		}
	}

	if (iBefore == Before_BothRolledBack || iBefore == Before_Confirmed)
	{
		Publish(szName, "", g_szReleases[Release_Major]);
		StartFrom(Start_Major, szName);
	}

	if (iBefore == Before_BothRolledBack)
	{
		Run(0, "rollback", szName);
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
		case Start_Regular: Run(0, "install", szName, g_szReleases[Release_First]);
		case Start_Major: Run(0, "install", szName, g_szReleases[Release_Major]);
	}
}

CheckByTimer()
{
	ForgetMessages();
	WriteStateNumber("last_check", 0);
	OnTimer();
	Deliver();
}

Run(const id, const szAction[], const szName[] = "", const szVersion[] = "")
{
	ForgetMessages();
	copy(g_szArguments[1], charsmax(g_szArguments[]), szAction);
	copy(g_szArguments[2], charsmax(g_szArguments[]), szName);
	copy(g_szArguments[3], charsmax(g_szArguments[]), szVersion);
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

Publish(const szName[], const szVersion[], const szMajor[] = "")
{
	copy(g_szReleased, charsmax(g_szReleased), szName);
	copy(g_szRelease, charsmax(g_szRelease), szVersion);
	copy(g_szMajor, charsmax(g_szMajor), szMajor);
}

SetSettings(const iAuto, const szExclude[])
{
	set_cvar_num("pu_auto_install", iAuto);
	set_cvar_string("pu_exclude", szExclude);
}

ForgetMessages()
{
	g_iLists = g_iManifests = g_iDownloads = 0;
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
