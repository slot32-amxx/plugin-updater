#!/usr/bin/env bash
# Puts a server together in build/server and runs the test scenarios on copies of it
set -euo pipefail
cd "$(dirname "$0")/.."
run=$PWD/build/server
game=$run/cstrike

case "${PLATFORM:=linux}" in
	linux) bin=linux32 python=python3 ;;
	windows) bin=win32 python=python ;;
esac

rm -rf "$run" && mkdir -p build && cp -r .server "$run"
cp -r .deps/rehlds/bin/$bin/. .deps/regamedll/bin/$bin/. "$run/"
mkdir -p "$game/addons"
cp -r .deps/metamod/addons/. .deps/amxx/addons/. .deps/easyhttp/addons/. "$game/addons/"

sed -i -E 's#^gamedll_linux.*#gamedll_linux "addons/metamod/metamod_i386.so"#; s#^gamedll .*#gamedll "addons/metamod/metamod.dll"#' "$game/liblist.gam"
printf 'linux addons/amxmodx/dlls/amxmodx_mm_i386.so\nwin32 addons/amxmodx/dlls/amxmodx_mm.dll\n' > "$game/addons/metamod/plugins.ini"

if [ "$PLATFORM" = windows ]; then
	# Without the number of the game the server hangs where Steam is not installed
	echo 10 > "$run/steam_appid.txt"
else
	chmod +x "$run/hlds_linux"
	# The server looks for the Steam client library in the home directory
	mkdir -p build/home/.steam/sdk32
	cp .server/steamclient.so build/home/.steam/sdk32/
fi

$python tests/run_scenarios.py "$@"
