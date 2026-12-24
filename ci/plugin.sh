# What is special about this plugin. All the other files in ci/ come from the standards and are the same everywhere

MODULES="fakemeta reapi easy_http"

EASYHTTP=https://github.com/Next21Team/AmxxEasyHttp/releases/download/1.5.0/AmxxEasyHttp-1.5.0
case "${PLATFORM:-linux}" in
	linux) EXTRA_PACKAGES=("easyhttp $EASYHTTP-linux-i386.zip be2cbcf41c61d1efc6edda8f16f093a7c990e53e079f1754a05e18a90015339a") ;;
	windows) EXTRA_PACKAGES=("easyhttp $EASYHTTP-windows-win32.zip e1437235389b0dec8504d0640ed7aca806996d665bf146f1783945a5d0631322") ;;
esac

compile_tests() {
	local source=$root/addons/amxmodx/scripting tests=$root/build/tests next=$root/build/next
	compile "$root/tests/driver.sma" "$tests/driver.amxx"
	compile "$root/tests/plugin_updater_local.sma" "$tests/plugin_updater_local.amxx" "-i$source"
	compile "$root/tests/plugin_updater_settings.sma" "$tests/plugin_updater_settings.amxx" "-i$source"

	compile_sample 1.0.0 SAMPLE_VERSION=100
	compile_sample 1.1.0 SAMPLE_VERSION=110
	compile_sample 1.1.0-dev SAMPLE_VERSION=111
	compile_sample 2.0.0 SAMPLE_VERSION=200
	compile_sample 2.1.0 SAMPLE_VERSION=210
	compile_sample fails SAMPLE_VERSION=110 SAMPLE_FAILS=1
	compile_sample missing-native SAMPLE_VERSION=110 SAMPLE_MISSING_NATIVE=1

	# The next version of the updater itself
	rm -rf "$next" && mkdir -p "$next"
	sed -E 's/^(new const PLUGIN_VERSION\[\] = "[0-9]+\.[0-9]+)\.[^"]*"/\1.999"/' "$source/plugin_updater.sma" > "$next/plugin_updater.sma"
	compile "$root/tests/plugin_updater_local.sma" "$tests/plugin_updater_local_next.amxx" "-i$next"
}

compile_sample() { # name, constants...
	compile "$root/tests/pu_sample.sma" "$root/build/tests/sample_$1.amxx" "${@:2}"
}

run_tests() {
	if [ "$PLATFORM" = windows ]; then python tests/run_scenarios.py; else python3 tests/run_scenarios.py; fi
}
