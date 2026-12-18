# shiploop hub: rules for a PR to this repo

- Before pushing a branch, run the scaffolded suite (`tools/suite-workspace.sh`, then `tools/run-suite.sh`) AND `bash tools/hub-context-pre-push.sh --run-all` from this checkout. The scaffolded run skips the hub-context tests and counts the skips as covered, so on its own it says nothing about them.
- A feature PR never touches `VERSION`, `.claude-plugin/*.json` or `CHANGELOG.md`. Write the user-facing changelog section in the PR body under `## Changelog`. The release is cut on main after merge: the section is staged in `CHANGELOG.md` and `tools/make-release.sh <version> --headline "..."` does the rest.
- Ticket text that says "PATCH release" means that post-merge step, which is not the PR author's.
