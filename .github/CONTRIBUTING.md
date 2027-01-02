# Contributing

## Open an issue first
Every PR needs an issue. Search the existing issues before opening a new one:
- If it's already been reported, use that issue.
- If that issue is closed, comment there saying why it should be reopened.

## Pull requests
- Link the issue with `Closes #N`, and keep the PR to what it asks for.
- Call out any behavior or rule changes explicitly in the PR description with reasoning,
  and update `docs/blocking-rules.md` or `docs/design-rules.md` accordingly in the same
  PR. No silent behavior or rule changes.
- Say how you tested it: the tests you added or ran, and a screen recording for UI changes.
- Say what you couldn't test. Screen Time, NFC and real location don't work in the simulator.
- Add review updates as separate commits so reviewers can see what changed.
  Follow the [PR history rules](../AGENTS.md#commits-and-prs). We squash on merge.
- CI must pass.

Build, test and project-file notes are in [AGENTS.md](../AGENTS.md).

## Behavior and rule changes
Expected blocking behavior and UI/UX rules live in
[docs/blocking-rules.md](../docs/blocking-rules.md) and
[docs/design-rules.md](../docs/design-rules.md).
- Do not change behavior or rules silently or as a side effect of another change.
- Any PR that adds or changes behavior or rules must state the change explicitly in the
  issue and PR description with clear reasoning (what changed and why), and must update
  the matching doc (including examples, if affected) in the same PR.
- If a PR has no behavior or rule changes, write "None" in the PR template's
  "Behavior or rule changes" section.

## Apple bugs
We prefer not to add workarounds for Apple bugs, especially in small features. A
workaround can break when iOS changes.
- Report the bug to Apple with [Feedback Assistant](https://feedbackassistant.apple.com).
  Add the feedback number or an Apple forum link to our issue.
- We add the [`Apple Issue`](https://github.com/normalengineering/normal/labels/Apple%20Issue)
  label and keep the issue open until Apple fixes the bug.
- If Apple confirms that iOS does this on purpose, we can consider a workaround. For
  example, [App Select warns people](../docs/blocking-rules.md#apple-screen-time-constraints)
  that iOS can change app tokens.

## AI tools
AI tools are accepted, but review everything they produce yourself before opening a PR.
You're responsible for the result.
- Say in the PR description which tools you used and for what. If an agent wrote code,
  add a `Co-authored-by: <agent> (<model>)` line there.
- Commits are authored by your own account only. Don't add an AI as author or co-author
  of a commit, including `Co-authored-by` trailers.
- Understand every change and be able to explain it. Reply to review comments yourself.
- Don't weaken or delete tests to make them pass.
- If tests need changing, provide justification.
- PRs that look unreviewed may be closed without review.

## Hard to reverse
Changes here can break installed apps, widgets or people's Shortcuts. Agree on them in
the issue first:
- SwiftData models, which need a migration
- Data shared through the App Group between the app and its extensions
- `normal://` links and widget intent and entity types
- Keychain items
- App Intents and Shortcuts names and parameters
- Screen Time store and activity names
- Entitlements and permission prompts

## Security
Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).
