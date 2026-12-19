# Working on Relay

For a requested release, push a new vMAJOR.MINOR.PATCH tag on the tested main commit. Monitor the release workflow and verify the published downloads. Do not move existing tags.

Use Git for every project update. Check status and fetch origin before editing. Preserve unrelated local changes. Edit src/Relay.cs and README.md, then run build.ps1 to test and regenerate the portable files. Review the diff, commit related changes together, push to the tracking branch and verify the remote commit. Never force-push or commit secrets, local settings, recordings or generated binaries.
Mac source lives in mac/main.swift. Check the macOS build on GitHub Actions before tagging a desktop release.
