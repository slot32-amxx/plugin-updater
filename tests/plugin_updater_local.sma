// PluginUpdater that works with the local server of tests/run_scenarios.py and writes its chat messages to chat.log.
// Nothing else differs from the release
#include <amxmodx>

#define PU_BASE_URL GetTestUrl()
#define PU_TIMER 1.0
#define PU_GREETING_DELAY 2.0

// Bots do not receive chat, so the messages for them are caught here
#define is_user_bot(%1) (!is_user_connected(%1))
#define client_print_color LogChat

stock GetTestUrl()
{
	new szUrl[96], iLength;
	read_file("test_url.txt", 0, szUrl, charsmax(szUrl), iLength);
	return szUrl;
}

stock LogChat(const id, const iSender, const szFormat[], any:...)
{
	#pragma unused id, iSender
	new szText[192];
	vformat(szText, charsmax(szText), szFormat, 4);
	write_file("chat.log", szText);
}

// ci/build.sh adds the directory of the plugin to the include paths
#include "plugin_updater.sma"
