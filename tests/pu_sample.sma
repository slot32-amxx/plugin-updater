// A plugin for PluginUpdater to update. ci/build.sh compiles it several times with different SAMPLE_ constants.
// It writes its file, version and a text from its language file to sample.log on every map
#include <amxmodx>

#pragma semicolon 1

#if SAMPLE_VERSION == 100
	new const VERSION[] = "1.0.0";
#elseif SAMPLE_VERSION == 110
	new const VERSION[] = "1.1.0";
#elseif SAMPLE_VERSION == 111
	new const VERSION[] = "1.1.0+a1b2c3d";
#elseif SAMPLE_VERSION == 200
	new const VERSION[] = "2.0.0";
#else
	new const VERSION[] = "2.1.0";
#endif

#if defined SAMPLE_MISSING_NATIVE
	native pu_sample_missing_native();
#endif

public plugin_init()
{
	register_plugin("Updater Sample", VERSION, "belomaxorka");

	new szFile[64], szName[64];
	get_plugin(-1, szFile, charsmax(szFile));
	copyc(szName, charsmax(szName), szFile, '.');

	register_dictionary(fmt("%s.txt", szName));
	write_file("sample.log", fmt("%s %s %L", szName, VERSION, LANG_SERVER, "SAMPLE_TEXT"));

#if defined SAMPLE_FAILS
	set_fail_state("This version is broken on purpose");
#endif

#if defined SAMPLE_MISSING_NATIVE
	pu_sample_missing_native();
#endif
}
