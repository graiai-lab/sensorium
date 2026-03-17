Run a pre-commit quality check on the sensorium project:

1. Run `flutter analyze` in `/home/grey/dev/graiai/sensorium` — zero warnings required.
2. Run `flutter test` in `/home/grey/dev/graiai/sensorium` — all tests must pass.
3. Run `git diff --stat` to see what files changed.
4. For each changed `.dart` file, review the diff for:
   - Missing `const` constructors (prefer_const_constructors)
   - Untested new public methods
   - Any cloud API calls or network requests (all inference must be on-device)
   - MDM feedback that suggests note changes (educational only — never suggest edits)
5. Report: pass/fail, any issues found, and whether the changes are ready to commit.
