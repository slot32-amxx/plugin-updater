"""Writes versions.json: the newest release for every first number of the version. PluginUpdater reads it from the release "dev".

The latest release alone is not enough: 2.0.0 hides 1.1.0 from the servers that stay with 1.x. Reads the releases of
the repository in GH_REPO with gh. Usage: output file.
"""
import json
import os
import re
import subprocess
import sys


def newest(releases):
    """Takes the releases as the API of GitHub returns them. Those without a manifest cannot be installed by the updater."""
    versions = {}
    for release in releases:
        match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", release["tag_name"])
        manifest = any(asset["name"] == "manifest.json" for asset in release["assets"])
        if match and manifest and not release["draft"] and not release["prerelease"]:
            number = tuple(map(int, match.groups()))
            versions[number[0]] = max(number, versions.get(number[0], number))
    return [".".join(map(str, versions[major])) for major in sorted(versions)]


if __name__ == "__main__":
    repo = os.environ["GH_REPO"]
    pages = subprocess.run(["gh", "api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100"], check=True, capture_output=True, encoding="utf-8").stdout
    versions = newest([release for page in json.loads(pages) for release in page])
    # The name of the file of a plugin has underscores where the repository has hyphens
    text = json.dumps({"schema": 1, "plugin": repo.split("/")[1].replace("-", "_"), "versions": versions}, indent=2)
    with open(sys.argv[1], "w", encoding="utf-8") as file:
        file.write(text + "\n")
    print(text)
