# Design Rules

Product philosophy, UX patterns, copy rules, and SwiftUI conventions for Normal. Read this before changing screens, flows, components, or user-facing text. Any PR that adds or changes behavior or rules covered here must call it out explicitly with reasoning in the PR and update this doc accordingly in the same PR.

## Product philosophy

- **Opt-in to use distractions:** Once blocked, apps stay blocked until deliberately unblocked with a physical key (NFC, QR/barcode, or Location) or a preset schedule.
  - Adding apps, websites, groups, or schedules never blocks them automatically, so users can finish editing before blocking.
- **External barrier only:** Regular unblocking must require something outside the phone (NFC tag, QR/barcode, or Location), never an on-phone bypass like "5 more minutes" or tapping through a prompt (only break-glass Emergency Unblock in Settings or a preset schedule can lift a block without a key). In With a Key mode, an edit session verified with a global key also covers saving a new App Select list, even if a block starts later in the session.
- **Calm, native utility:** Free, open-source, no subscriptions, paywalls, guilt trips, or dark patterns. Feel like a first-party iOS app.
- **100% local and offline:** No accounts, cloud sync, analytics, telemetry, or third-party dependencies. Never add network calls.
- **Tighten effortlessly, protect consistently:** Never add friction to tightening; never silently loosen a protection.
- **Be honest about iOS limits:** Explain Apple-imposed friction plainly (50-item cap, 20-activity cap, re-selecting after picker edits, rotating NFC UIDs, 8h Live Activity cap).

## Information architecture

Keep the layered mental model consistent across onboarding, empty states, settings, and FAQ:

1. **Key blocking:** Select apps (`App Select`) and block/unblock with physical keys (`Keys`: Location, NFC, QR/barcode) and timed unblocks (`Home`).
2. **Groups and Schedules:** **Groups** block/unblock specific app subsets (with optional group keys, while main Keys still unblock any group); **Schedules** automate recurring days and timeframes.
3. **Max Daily Limits:** Separate-store backup ceiling (`Settings → Max Daily Limits`, also usable standalone); once reached, keys cannot unblock those apps. If any limits exist, Home shows a separate row in Status, even when App Select is empty. Home and Settings show Off if monitoring failed, Paused after an Emergency Unblock, or how close the limits are to being reached. Daily limits never count toward `X of Y Blocked`, the block status title, or `Unblock All`.
- **Break-glass:** `Settings → Emergency Unblock` (3 rolling 6-month uses; kept inside Settings, never on Home).

**Navigation:** 5 tabs (`Home`, `Groups`, `Schedules`, `App Select`, `Keys`) plus toolbar buttons for `Settings` (sheet with `General`, `Emergency Unblock`, `FAQ`, and `Donate` tabs) and `Donate` (hideable in Appearance; the Settings `Donate` tab stays visible). Use `ContentUnavailableView` for empty states, naming the prerequisite (`Select Apps First`, `No Keys`, `No Groups`, `No Schedules`, `Apps Blocked`) with a direct action button when helpful.

## Vocabulary and copy

- **Always `block` / `unblock`, never `lock` / `unlock`** across all UI, widgets, Shortcuts, onboarding, and FAQ (`normal://unlock` URL scheme is frozen for backwards compatibility).
- **App Select warnings** use short, direct English. For ordinary edits, explain that iOS can change app identifiers, affected schedules turn off and apps can block again. For a verified With a Key edit, explain before opening the picker that saving changes unblocks apps and websites and ends all breaks. Mention groups and schedules only if the user has them. Mention Max Daily Limits if the user has saved a limit, even before they reach it. Use explicit Cancel and Save actions in the picker. Explain how to repair an affected schedule and enable it explicitly.
- **Screen Time selection warnings.** Show each selection count over 50. Explain that the limit applies to items blocked at the same time. Mention Max Daily Limits only if they add to a count over 50 or exceed 50 on their own. Explain that they start blocking once reached. Use an inline yellow warning with a border and keep saving available. Collapse “How the limit works” by default. Include examples for mixed types and blocking 51 apps at once. Only mention that overlap may help when each list fits on its own.
- **Never fail silently:** Surface errors and degraded timing (such as 30-minute heartbeat fallback or daily-limit registration failure) via alerts or inline `MessageView`. If a link replaces a key request, show the new request in the same sheet. Wait for that sheet to close before showing an error or timing warning.
- **Strings:** English-only in `Normal/Resources/Localizable.xcstrings`; sync via `xcodebuild -exportLocalizations` (see `AGENTS.md`), never edit by hand.

## Visual system and SwiftUI

- **Native first:** Use standard `List`, `Form`, `NavigationStack`, `Section`, SF Symbols, and semantic styles. FAQ and Emergency Unblock use a `ScrollView` with `GroupedSection` cards so expanding an answer moves the rows below it smoothly.
- **Expandable answers.** Skip the animation when Reduce Motion is on. Announce whether each question is expanded or collapsed. Only expose the instructions for open methods, even when the parent answer is open. Remember each method’s state while the FAQ stays on screen.
- **Tokens & shared components:** Use `DS` (`DesignTokens.swift`) instead of hardcoded spacing/radii/opacities. Reuse `GlassCard`, `PrimaryActionButton`, `SecondaryTextButton`, `AdaptiveStack`, `AdaptivePickerStyle`, `CloseButton`, `FooterMessage`, `MessageView`, `SummaryRow`, `CountRow`, `CountChevronRow`, `KeyProtectedToggle`, `ReorderableListView`, `SelectionIconRow`, `ExpandableSection`, `GroupedSection`, `UnblockingDefaultsSection`, `editProtectionBar`, `activeEditSessionBar`, and `editUnblockHost`.
- **Semantic colors:** `.tint`/`.blue` (primary actions, Block All, info), `.red` (destructive, Unblock All, errors, Block Radius, reached limits), `.orange` (warnings, pauses, cooldowns), `.green` (verified states, Unblock Radius).
- **iOS 17.4–26 & iPad:** Minimum target is iOS/iPadOS 17.4. Gate iOS 18+ (`Tab`, Control Center) and iOS 26+ (`.glassEffect`, `Button(role: .close)`, `.buttonStyle(.glass)`, `app.shadow`) with `#available` fallbacks. Check hardware capabilities for iPad (e.g., hide NFC when unavailable).

## Interaction, safety, and accessibility

- In **New Group**, keep draft keys while the user chooses websites or opens other screens in the sheet. Store nothing until Save, then save the group and its keys together. If the database rejects them, keep the form open for another try. If they save and only the block refresh fails, keep both. Show the group in the list only after it saves. Cancelling or swiping the sheet away discards the draft.
- **Stable prompt hosts:** Attach `.protectedAction(...)` and forms at the list/screen level, never to a row or a toolbar button. SwiftUI can recreate those while the form is open. The form then starts over and unsaved changes are lost, for example after leaving the app, or after a menu or alert on iOS 26. A repair picker may stay on its card, because the card keeps its draft.
- **Editing:** General Settings offers When All Apps Unblocked first and With a Key as an opt-in. Show the reason editing is blocked in the footer. A clear main store permits editing during a break. In With a Key mode, offer Unblock Editing when verification is needed. Show the remaining time or permanent status and Block Editing during an edit session. Home lets users end the session even during a block.
- **Failed edits.** When Normal rejects a key change, group edit or schedule copy, explain what the user can do next. If the main store is blocked, ask them to unblock all apps and websites first. If it is clear and a key is required, point to Unblock Editing. Keep that button available on the current screen, including location key details. If Normal cannot verify access or the save fails, ask them to try again in a moment.
- **Checking blocks:** If a foreground check fails, show “Checking your blocks…” on Home and in affected editors. Keep saved items readable and pause changes that depend on the main store. Dismiss any open key prompt for editing or changing this setting. Restore access automatically when the check succeeds and the usual editing rules allow it. Do not ask the user to unblock apps while their status is unknown.
- **Read-only forms:** Keep existing groups, schedules and keys inspectable when editing is blocked. A group or schedule without a global key remains read-only. Keep adding websites and changing group defaults available. Allow adding the first supported global key for recovery. Only the main App Select picker can open over a live block after global key verification. Keep blocks in place until the user saves a changed selection. Explain a failed group or schedule repair in the sheet. If a live block closes a repair picker, tell the user how to retry on the card, even before Done. Update the instructions when the user unblocks all apps, needs a key, clears App Select or can edit again. Clear the notice when the picker reopens. Keep other save errors in the open picker. Keep the draft in memory until the user retries the same group or schedule. Adding a missing website back to App Select can make the saved item valid. Keep the retry on its card and leave its usual controls available. Restore only choices that were available when the picker closed and are still in App Select. Discard the draft if the saved selection or website setting differs at retry. Cancel and successful saves discard the draft.
- **Destructive safety & haptics:** Confirm deletions via `deleteConfirmation(...)`, prevent deleting the last global key, discard staged group keys on cancel, and fire `UIImpactFeedbackGenerator(style: .medium)` on block/unblock.
- **Just-in-time permissions:** Request Screen Time in onboarding (and lazily via `ScreenTimeGuardModifier`), Camera on scan, and Location on key setup/check.
- **Dynamic Type & VoiceOver:** Every screen must work at the largest accessibility sizes: use `AdaptiveStack`, `.adaptivePickerStyle()`, stacked `DatePicker` labels, `.large` sheets, single-line `SelectionIconRow` overflow counts, and untruncated Live Activity text. Add `.accessibilityLabel` on icon-only controls, `.accessibilityHidden(true)` on decorative glyphs, `.accessibilityAddTraits(.isSelected)` on custom selectable rows, and dotted `.accessibilityIdentifier`s for `NormalUITests`.

## Alignment

- Agree on any "Hard to reverse" change in the GitHub issue first (see `.github/CONTRIBUTING.md`).
- Call out any new or changed behavior or rules explicitly with reasoning in the PR and update `docs/design-rules.md` or `docs/blocking-rules.md` accordingly in the same PR.
