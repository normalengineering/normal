# AGENTS.md

Normal is an iOS Screen Time blocker in SwiftUI and SwiftData, using FamilyControls,
ManagedSettings and DeviceActivity. It has no third-party dependencies.

## Targets
- `Normal`: the app
- `NormalMonitor`: DeviceActivity extension (schedules, timed unblock expiry)
- `NormalShield`: shield screen
- `NormalWidget`: widgets, Live Activity, controls
- `Shared/`: code used by the app and the extensions

## Expected behavior and design docs
- Read `docs/blocking-rules.md` before changing blocking, keys, schedules, timed unblocks,
  daily limits, intents, or extensions.
- Read `docs/design-rules.md` before changing screens, flows, components, or user-facing copy.
- Read "Apple bugs" in `.github/CONTRIBUTING.md` before adding a workaround for iOS.
- Never silently change behavior or rules. If a request conflicts with a rule in these
  docs, call it out explicitly and confirm with the user before changing behavior.
- Any PR that adds or changes behavior or rules must call it out explicitly in the PR's
  "Behavior or rule changes" section with clear reasoning (what changed and why), and must
  update `docs/blocking-rules.md` or `docs/design-rules.md` accordingly in the same PR.

## Build and test
```sh
python3 scripts/test.py unit
python3 scripts/test.py unit KeyMigrationTests 'KeyTests/storesNameAndType()'
python3 scripts/test.py ui BlockingUITests/testBlockAllThenPermanentUnblock
```
- Use `scripts/test.py` for local tests instead of plain `xcodebuild test`. It takes a free
  simulator (or the one you pass with `--simulator <UDID>`), builds into `.build/`, and fails
  if a name doesn't match any test. It doesn't work in a sandbox.
- Unit tests use Swift Testing. To run a single one, write its full name with the parentheses
  and argument labels, such as `'BackgroundLocationVerifierTests/rejectsInaccurateFix(_:)'`.
  Run the whole unit suite before opening a PR. CI runs it on every PR.
- UI tests use XCTest and run on the newest installed iOS. Run only the ones your change
  affects, and the whole suite on CI: `gh workflow run ui-tests.yml --ref <branch>`. It runs a
  failing test up to 3 times, so read the summary even if the run is green. A cancelled run or
  "job was not acquired" doesn't count as tested.
- UI tests launch with `-uiTestMode -uiTestSkipOnboarding`, which stub Screen Time, NFC,
  the camera and location. Other seeds are in `Normal/App/UITestSupport.swift`.
- Screen Time, NFC and real location don't work in the simulator. Say what you couldn't test.

## Project file
Folders are synchronized groups. Target membership comes from exception lists in
`Normal.xcodeproj/project.pbxproj`:
- A new `Shared/` file used by an extension goes in that extension's
  `Exceptions for "Shared" folder in "<Target>" target` list. Otherwise only the
  extension fails, with "cannot find type in scope".
- A new `NormalUITests/` file goes in both of that folder's lists (`NormalUITests`
  and `Normal`), or it compiles into the app.
- New `NormalTests/` files need nothing.
- Don't change `CURRENT_PROJECT_VERSION`. Version changes only touch `MARKETING_VERSION`.

## Code
- Format before committing: `xcrun swift-format format -i -r -p .` (config in `.swift-format`).
  CI fails on any formatting difference.
- User-facing text lives in `Normal/Resources/Localizable.xcstrings` (English only).
  Xcode generates it, so don't edit it by hand. After changing text, sync it and commit
  the result. This adds new strings and removes unused ones; Xcode adds the comments
  when the project is next built in Xcode.
  ```sh
  xcodebuild -exportLocalizations -project Normal.xcodeproj -scheme Normal \
    -localizationPath /tmp/normal-loc -exportLanguage en
  ```
- Say block/unblock, not lock/unlock.
- Don't add code comments. Explain the reasoning in the PR.
- In tests, inject `now` instead of sleeping, put `.timeLimit` on tests that wait,
  and save SwiftData contexts explicitly.
- Don't weaken or delete tests to make them pass. If a test needs to change, say why
  in the PR.

## Commits and PRs
- Every PR needs an issue. Link it with `Closes #N`.
- Keep changes to what the issue asks for.
- Add each change to an open PR as a separate commit. Do not amend, squash
  or rebase published commits. Never force-push to the PR branch.
  Merge the base branch into the PR branch when needed.
  Squash only when merging the PR.
- Commits are authored by the human's account only. Never add an AI as author or
  co-author of a commit, including `Co-authored-by` trailers. Put
  `Co-authored-by: <agent> (<model>)` in the PR description instead.
- Fill in `.github/pull_request_template.md`, including explicit reasoning in
  "Behavior or rule changes" (or "None"), and update `docs/blocking-rules.md` or
  `docs/design-rules.md` in the same PR whenever behavior or rules change.
- Changes to the areas under "Hard to reverse" in `.github/CONTRIBUTING.md` must be
  agreed in the issue first.
