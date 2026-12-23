#!/usr/bin/env bash
# Compiles the plugins into build/plugins and the tests into build/tests
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
scripting=$root/.deps/amxx/addons/amxmodx/scripting

compile() { # source, output file, constants...
	local source=$1 out=$2 log
	shift 2
	mkdir -p "$(dirname "$out")"
	# The compiler looks for its library in the current directory
	log=$(cd "$scripting" && ./amxxpc "$source" "-i$scripting/include" "-i$root/addons/amxmodx/scripting/include" \
		"-i$root/.deps/easyhttp/addons/amxmodx/scripting/include" "-o$out" "$@" 2>&1) || true
	echo "$log"
	if [ ! -s "$out" ] || grep -qE ' : (warning|error|fatal error) ' <<< "$log"; then
		echo "Failed to compile $source without warnings" >&2
		exit 1
	fi
}

rm -rf build/plugins build/tests
chmod +x "$scripting/amxxpc"
for source in "$root"/addons/amxmodx/scripting/*.sma; do
	compile "$source" "$root/build/plugins/$(basename "$source" .sma).amxx"
done

tests=$root/build/tests
compile "$root/tests/driver.sma" "$tests/driver.amxx"
compile "$root/tests/plugin_updater_local.sma" "$tests/plugin_updater.amxx" "-i$root/addons/amxmodx/scripting"

sample() { compile "$root/tests/pu_sample.sma" "$tests/sample_$1.amxx" "${@:2}"; }
sample 1.0.0 SAMPLE_VERSION=100
sample 1.1.0 SAMPLE_VERSION=110
sample 1.1.0-dev SAMPLE_VERSION=111
sample 2.0.0 SAMPLE_VERSION=200
sample fails SAMPLE_VERSION=110 SAMPLE_FAILS=1
sample missing-native SAMPLE_VERSION=110 SAMPLE_MISSING_NATIVE=1

# The next version of the updater itself
next=$root/build/next
rm -rf "$next" && mkdir -p "$next"
sed -E 's/^(new const PLUGIN_VERSION\[\] = "[0-9]+\.[0-9]+)\.[^"]*"/\1.999"/' addons/amxmodx/scripting/plugin_updater.sma > "$next/plugin_updater.sma"
compile "$root/tests/plugin_updater_local.sma" "$tests/plugin_updater_next.amxx" "-i$next"
