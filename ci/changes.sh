#!/usr/bin/env bash
# Prints full=true if the plugin has to be built and tested, full=false if only the texts below have changed.
# Always full: a release, the first build of main, and when there is any doubt
set -euo pipefail
cd "$(dirname "$0")/.."

# None of these gets into the archive or is read by the tests. Everything that is not here is tested, new files too
texts='(README|CHANGELOG|CONTRIBUTING|AGENTS|CLAUDE)\.md|LICENSE|tests/MODES\.md'
texts+='|\.github/images/.+|\.github/ISSUE_TEMPLATE/.+|\.github/pull_request_template\.md'

case "${GITHUB_EVENT_NAME:-} ${GITHUB_REF:-}" in
	# GitHub checks a pull request as a merge commit, its first parent is the target branch
	"pull_request "*) base=HEAD^1 ;;
	# Not the previous commit: its build may have failed or may have been replaced by this one. The tag "dev" stays on
	# the last commit that was tested and published
	"push refs/heads/main")
		base=refs/tags/dev
		git fetch -q --depth 1 origin "+$base:$base" || true
		;;
	*) base= ;;
esac

if [ -z "$base" ] || ! git rev-parse -q --verify "$base^{commit}" > /dev/null; then
	echo "Nothing to compare with" >&2
	echo full=true
	exit
fi

# Without --no-renames a file moved from addons/ would be listed only under its new name
changed=$(git diff --no-renames --name-only "$base" HEAD)
printf 'Changed since %s:\n%s\n' "$base" "${changed:-nothing}" >&2
# Nothing has changed when somebody starts the build again, then it has to be a real one
if [ -z "$changed" ] || grep -qvxE "$texts" <<< "$changed"; then
	echo full=true
else
	echo full=false
fi
