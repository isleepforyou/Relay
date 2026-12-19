# Working on Relay

For a requested release, push a new vMAJOR.MINOR.PATCH tag on the tested main commit. Monitor the release workflow and verify the published downloads. Do not move existing tags.

Use Git for every project update. Check status and fetch origin before editing. Preserve unrelated local changes. Edit src/Relay.cs and README.md, then run build.ps1 to test and regenerate the portable files. Review the diff, commit related changes together, push to the tracking branch and verify the remote commit. Never force-push or commit secrets, local settings, recordings or generated binaries.
Mac source lives in mac/main.swift. Check the macOS build on GitHub Actions before tagging a desktop release.

After each release you publish, install it on this Windows PC as part of the same task. From the repository run install-release.ps1 with -Tag and the published version. Wait for idle if needed. Verify the running process, shortcut readiness, unchanged encrypted settings and the release checksum. Compile tests/ServiceCheck.cs with src/Relay.cs using the same references as build.ps1 and /main:ServiceCheck. Run that no-audio Scribe check locally after installation. Never print keys or move settings. Report any failed checks. The Mac build targets Apple silicon only.
