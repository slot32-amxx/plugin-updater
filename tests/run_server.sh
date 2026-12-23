#!/usr/bin/env bash
# Puts a server together in build/server and runs the test scenarios on copies of it
set -euo pipefail
cd "$(dirname "$0")/.."
run=$PWD/build/server
game=$run/cstrike

rm -rf "$run" && cp -r .server "$run"
cp -r .deps/rehlds/bin/linux32/. "$run/"
cp -r .deps/regamedll/bin/linux32/. "$run/"
mkdir -p "$game/addons"
cp -r .deps/metamod/addons/. .deps/amxx/addons/. .deps/easyhttp/addons/. "$game/addons/"

sed -i 's#^gamedll_linux.*#gamedll_linux "addons/metamod/metamod_i386.so"#' "$game/liblist.gam"
echo 'linux addons/amxmodx/dlls/amxmodx_mm_i386.so' > "$game/addons/metamod/plugins.ini"
chmod +x "$run/hlds_linux"

# The server looks for the Steam client library in the home directory
mkdir -p build/home/.steam/sdk32
cp .server/steamclient.so build/home/.steam/sdk32/

python3 tests/run_scenarios.py "$@"
