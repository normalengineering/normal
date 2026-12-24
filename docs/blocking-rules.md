# Blocking Rules

Expected behavior, precedence, and invariants for Normal's blocking engine, keys, schedules, daily limits, and Screen Time extensions. Read this before changing blocking logic, models, intents, or extensions. Any PR that adds or changes behavior or rules covered here must call it out explicitly with reasoning in the PR and update this doc accordingly in the same PR. See [Examples](#examples) for worked scenarios.

## Core principles

- **Opt-in to use distractions.** Once blocked (manually or by a block schedule), apps stay blocked until intentionally unblocked with a key or a preset schedule.
  - Adding apps, custom websites, groups, or schedules does not block them right away, so you can finish setting them up before blocking. (Re-adding an item that a running timed schedule still lists blocks it right away unless a manual change since the schedule started overrides it, or when an active timed `Unblock All` ends; a permanent schedule picks it up at its next start.)
  - Exception: **Max Daily Limits** work standalone without keys. Key blocking (opt-in unblocks) is the intended default, with Max Daily Limits as a backup layer for extra strictness. Normal encourages pairing them, but does not enforce it.
- **Tighten freely, prove to weaken.** Tightening (blocking, adding custom websites, adding/lowering a daily limit, enabling Adult Content or Prevent App Deletion) never requires proving a key (only that a usable global key exists on the device). Weakening always requires proof: a scoped key, unblocking all apps to edit, a daily-limit cooldown, or Emergency Unblock.
- **External barrier only.** Regular unblocking must require something outside the phone (NFC tag, QR/barcode, or Location), never an on-phone bypass like "5 more minutes" or tapping through a prompt (only break-glass Emergency Unblock or a preset schedule can lift a block without a key).
- **Fail closed.** When something fails or ties, keep apps blocked: exact timestamp ties go to **Block**; at iOS's 20-activity cap, timed unblocks require `reblockHeartbeat` to be running. If acquiring `shields.lock` fails (such as `EPERM`/`EACCES` while locked or file-descriptor errors), reconciliation is skipped and current shields stay unchanged (including an expired timer remaining unblocked until the lock succeeds); manual actions (blocking, unblocking, restriction toggles, active-timer edits, deleting a group with an active timer, and Emergency Unblock) are rejected with an alert and not retried.
- **Never trap a user without a key.** Even `.tighten` (blocking) refuses to run if no usable global key exists on the device (e.g., NFC-only on iPad, or group keys without a global key), and the last global key cannot be deleted.
- **On-device only.** No accounts, network calls, or remote overrides.

## Layers and precedence

Apple enforces shields via `ManagedSettingsStore` and unions restrictions across stores. Normal uses **two stores**: Apple's built-in unnamed store (`ManagedSettingsStore()`, kept unnamed so upgrades don't strand shields) and `ManagedSettingsStore(named: .dailyLimits)` so unblocking the default store cannot lift a reached daily limit. All background monitoring still shares Apple's single per-app `DeviceActivityCenter` (20-activity cap).

| Layer | Store | Controls | Overridden by |
|---|---|---|---|
| **Max Daily Limits** | `ManagedSettingsStore(named: .dailyLimits)` | Reached daily limits | Daily reset, Emergency Unblock, or allowed loosening/deletion (never keys, timed unblocks, or schedules) |
| **Default blocking** | `ManagedSettingsStore()` | Manual blocks, timed unblocks, schedules, Custom Websites, Adult Content, Hide Blocked Apps, Prevent App Deletion | Per-token rules below |

### Per-token resolution (default store)
Apps (`ApplicationToken`), web domains (`WebDomainToken`), categories (`ActivityCategoryToken`), and normalized custom websites (`String`) resolve independently:

1. **Active timed unblock.** A timed unblock stays active until `endDate`. At `endDate`, it ends.
   - **Scope:** A timed `Unblock All` (main timer) applies to every item. This includes items that are only in a schedule. A group timed unblock applies only to its own items.
   - **Schedules:** An active timed unblock overrides **all schedules** for the items it applies to. Even a block schedule that starts later does not take effect until the timer ends.
   - **Manual override:** Only a manual action at or after `startDate` overrides an active timed unblock. That manual change stays in effect after the timer ends.
2. **Schedules and manual state.** Each manual entry, preserved permanent-schedule entry, and active schedule claim has `(isBlocked, date)`. **Latest timestamp wins; exact ties go to Block.** Schedule order never matters. `Block All` and permanent `Unblock All` reset the manual baseline to `now` (clearing preserved schedule entries and suppressing running schedules until their next start); newer manual entries supersede and clear preserved schedule entries for those items, while active timed unblocks override them.
3. **Block Adult Websites (`adultContentEnabled`).** Uses **Apple's built-in adult filter** via `WebContentSettings.FilterPolicy.auto(domains)` (no Normal-maintained list). Shares `webContent.blockedByFilter` with Custom Websites (`.auto(domains)` when on; `.specific(domains)` or `nil` when off) so toggling one never clears the other. Independent of manual blocks, schedules, timers, and `activeShieldCount()`; disabling requires a **global key** or Emergency Unblock.
4. **Hide Blocked Apps (`hideBlockedAppsEnabled`).** Uses **Apple's `application.blockedApplications`** to hide individually shielded default-store apps from Home Screen, App Library, and Search (auto-unhides on unblock). Apple's API takes `Application` tokens only, so **categories are never hidden**, nor are `.dailyLimits`-only shields.

## App selection, groups, and custom websites

- **Main selection (`SelectedApps`):** Master pool for `Block All`, `Groups`, and `Schedules`. When `SelectedApps` has no items to block, Home still shows an `Unblock All` recovery button (always permanent, skipping duration selection and clearing all active timers) while default-store shields remain active, and still shows the Prevent App Deletion toggle while Prevent App Deletion is active.
- **Groups:** Block/unblock subsets of main selection (including website-only selections when Custom Websites is enabled) independently, with optional group keys, group timed unblocks, and per-group default duration/key. Requires ≥1 global key to create, edit, re-select, or delete groups (and a usable global key on the device to block). Without a global key, existing groups open read-only; default duration and key stay editable, and group keys stay deletable when unblocked. Implemented as selection shortcuts writing per-token manual entries; apps shared across groups are last-write-wins.
- **Opaque tokens & `needsSync`:** Apple owns `FamilyActivityPicker` and issues opaque privacy tokens per edit (Normal never sees app names or bundle IDs). Main-selection edits can leave Groups/Schedules with stale tokens or removed websites; affected cards dim and lock actions until re-selected.
  - **Unconfirmed removals:** A removal is confirmed only when an edit just removes items, or empties that type. Otherwise removed items stay in schedules and group timers until re-selected, and re-block when a group timer ends.
  - **Apps to category:** Replacing individual apps with a category removes those apps from stored schedules, which stop blocking them until re-selected.
  - **Re-adding items:** Re-adding an item that a running timed schedule still lists blocks it right away unless a manual change since the schedule started overrides it (or when an active timed `Unblock All` ends); a permanent schedule picks it up at its next start after any active timed `Unblock All` ends.
- **Custom Websites:** Blocklist-only (no allowlist), enforced by **Apple's `webContent.blockedByFilter`** (native browser restriction page, not `NormalShield`). Domains are normalized (lowercased, scheme/path/query/fragment/userinfo/port and one leading `www.` stripped, valid multi-label domain). Gated by `enableCustomDomains`; adding saves while blocked without blocking right away (takes effect on the next `Block All`, when an active timed `Unblock All` ends, or right away if a running timed schedule still lists it and no later manual change overrides it), removing is blocked when `activeShieldCount() > 0`, and turning the toggle off is disabled when `activeShieldCount() > 0`. Turning it off clears website blocks, removes websites from running timers and schedules, ends a website-only timed `Unblock All` (keeping app-only group blocks and timers intact), and, if App Select has no apps and a timed `Unblock All` is active, turns off Prevent App Deletion when `Block All` turned it on. Turning it on works like adding those websites. While it is off, website-only schedules dim and say to turn it on.

## Editing while blocked

When `activeShieldCount() > 0` in the default store:
- **Blocked:** App Select picker, removing Custom Websites, turning off `Enable Custom Websites`, creating/editing/deleting Groups, Group Keys, Schedules, and Keys (except adding a first global key when none exist). Existing Groups, Schedules, and Keys open read-only.
- **Allowed:** Adding Custom Websites in App Select (not in Groups or Schedules), turning on `Enable Custom Websites`, reordering Groups, Schedules, and Keys (order never affects blocking), changing a group's `Default Duration`/`Default Key`, and non-weakening Settings (Unblock Durations, app defaults, Hide Blocked Apps, Prevent App Deletion on Block All, Skip Block Without Key Confirmation, Live Activity, Appearance).
- **Separate gates:** `Block Adult Websites` and `Prevent App Deletion` use `KeyProtectedToggle` (global key to disable); Max Daily Limits use the time-locked policy below.

## Keys and verification

- **Global (main) keys (`groupID == nil`, Keys tab):** Work everywhere, including **every group**, even groups with their own group keys. Deletable when unblocked, except you cannot delete the last global key. Global location keys can only be deleted from the Keys tab, never from a group's location picker.
- **Group keys (`groupID != nil`):** Unblock only their own group; never replace global keys or satisfy global actions. Stored separately from global keys (even if the same physical tag, code, or location is registered for both), so deleting a group key never affects global keys. Deletable when unblocked (including the last key in a group); deleting a group deletes its keys.
- **Storage & immutability:** NFC/QR/Barcode values are salted PBKDF2-HMAC-SHA256 hashes (100,000 rounds, 16-byte salt), never plaintext. Only a key's name can be edited after creation.
- **NFC Tag:** Identified by tag UID (not payload). Reject unsupported tags, 4-byte random UIDs (`0x08` prefix), and ICAO MRTD passports. Excluded on devices without NFC (e.g., iPad).
- **QR Code / Barcode:** Supports QR and standard 1D/2D barcodes. Not auto-selected as an in-app default (avoids unexpected camera popups), though explicit Widget/Shortcut requests can open it directly.
- **Location:**
  - **Unblock Radius** (inside *any* zone; elsewhere denied) vs. **Block Radius** (outside *all* zones; inside any zone denied).
  - **Mutually exclusive app-wide** (across global and group keys; delete all location keys to switch): mixing both modes is ambiguous because areas outside the zones cannot be both denied (Unblock Radius) and allowed (Block Radius).
  - Reject software-simulated fixes, fixes >30s old or >5s in the future, and negative accuracy. In-app checks `distance <= radius` (accepts ≤30s cache). Background (Shortcuts) requires Always + Precise Location, no cache, `horizontalAccuracy <= 100 m`, and accuracy-bounded certainty (`nearestEdge + accuracy <= 0` inside; `nearestEdge - accuracy > 0` outside) within 15s (short-circuiting if unreachable at 35 m/s).
- **Flows:** `.tighten` requires a usable global key on the device and shows the picker with **Block without key** bypass (confirmed unless `skipBlockWithoutKeyConfirmation` is on). `.weaken` forbids bypass and auto-selects in order: `requestedKeyType` → `defaultKeyType` (if NFC/Location) → sole available type (if NFC/Location) → picker.

## Timed unblocks

- **Durations:** 15m (`900 s`) to 23h 55m (`86,100 s`) in 5m steps; 4 presets (`15m`, `30m`, `1h`, `4h`), 1–8 customizable in Settings (deleting the default clears it to ask). Cascade: explicit request → group override (`.none` asks, `.value` if saved, `.appDefault` inherits) → app default → ask.
- **`Unblock All` vs. group & overlap:** Starting a timed `Unblock All` (main timer) or running a permanent `Unblock All` cancels all active timers; `Block All` clears all timers; `Block Group`, permanent group unblock, and deleting a group cancel only that group's timer (deleting a group reconciles shields right away). Multiple groups can run concurrently. Pure-subset groups already unblocked show `.none` (`Unblocked`) so no second timer can start. On partially overlapping groups, expired timers simply drop their unblock claim, so **the longest active timer wins** for shared apps.
- **Expiry & edits:** iOS wakes `NormalMonitor` at interval end (1 slot per timer). Stored `endDate` floors to whole seconds; registered window floors to `15m + 1s`. Expired timer records stay persisted (keeping `reblockHeartbeat` needed on sync, though registration itself can still fail) until reconciliation succeeds, and `ShieldReconciler.reconcile` prunes expired records atomically under `shields.lock` (the app retires `reblockHeartbeat`, never `NormalMonitor`). Editing main selection during a timed `Unblock All` unblocks removed items now (clearing unconfirmed pre-timer blocks without dropping post-timer manual blocks) and marks added items blocked at `startDate - 1s` (blocking at expiry); emptying App Select cancels all timers (except domain-only transitions when App Select already has no apps, which cancel only the main timer and website-only group timers while keeping app-only group blocks and timers intact) and lifts `Block All`-owned Prevent App Deletion only when a timed `Unblock All` is active (separately enabled Prevent App Deletion always stays on). Confirmed main-selection removals also prune active group timers (cancelling any group timer that becomes empty). Editing a group during an active group timed unblock narrows (never expands) the unblock to the intersection of old and new items and reconciles shields right away so removed items re-block immediately, cancelling the timer and reconciling if the intersection becomes empty or the stored timer record is missing or unreadable.

## Schedules

- **Role & prerequisites:** Automate recurring block/unblock subsets (`Timed` window or `Permanent` trigger). Requires non-empty main app selection, ≥1 global key, `activeShieldCount() == 0`, ≥1 weekday, and ≥15m duration (timed). Each enabled schedule takes 1 repeating `DeviceActivityCenter` slot.
- **Midnight wrap & DST:** `end <= start` wraps to the next day (the resolver uses the full 24h duration; only the registered `DeviceActivitySchedule` monitor window caps at `23h 59m 59s`). Weekdays match the **start day**. Timed ends use local wall-clock time across DST.
- **Timed vs. Permanent & overlap:** Timed schedules apply only during `[start, end)` and revert afterward; Permanent schedules hold until superseded (new permanent schedules store the 15m minimum duration; existing and converted permanent schedules keep their stored duration, floored to 15m). Editing, disabling, or deleting a fired permanent schedule preserves its applied state until a later manual action or schedule start. Converting an active timed schedule to permanent with the same direction preserves its active state for the kept items (removing items in the same save does not preserve them); activating a running timed unblock (enabling it mid-window, changing its rules, or converting a permanent unblock to it) skips preservation for a converted permanent unblock and clears preserved schedule unblocks for its items (and for any items removed from the converted permanent unblock) so the timed window re-blocks when it ends and removed items re-block immediately (a permanent block is still preserved so it returns when the window ends). On overlap, the **later-starting schedule overtakes** the earlier one for its duration (either direction) and reverts when the inner window ends; exact ties go to Block.
- **Save, rename & heartbeat:** Enabling or changing a timed schedule's rules bumps `activatedAt = now`; editing an enabled permanent schedule's rules schedules its next activation for the next start (DST-safe) without retroactively firing; renaming (or reordering websites) never bumps `activatedAt` or clears manual overrides. If saving preserved schedule state fails on `shields.lock`, schedule edits and deletes fail closed and roll back without changing SwiftData, stored DTOs, or monitors. Register `reblockHeartbeat` before schedules so it claims a slot first; while `reblockHeartbeat` is active, overflowing schedules still save and run up to 30m late with a warning.

## Max Daily Limits

- **Scope & metering:** Independent of `SelectedApps` (no Custom Websites); items in one limit share a daily allowance (`5m`–`23h 55m`), no duplicate tokens across limits. **iOS meters usage via `DeviceActivityEvent`** (all limits share 1 `usageLimits_daily` slot) and wakes `NormalMonitor` at `3m` warning and threshold. Normal never reads raw totals.
- **Reset & callback defenses:** Shared daily reset time (default midnight, no rollover); `expiresAt` blocks clock-rollback refunds. Day-1 limits set `includesPastActivity = false` (counts only post-creation usage); day 2+ sets `true` (re-registration cannot refund usage). States advance monotonically (`.under → .warning → .reached`); drop impossible, overridden, unknown, or spurious start-grace (`10s`) callbacks. Heartbeat repairs dropped monitoring/events using content fingerprinting.
- **Time-locked edit policy:** Tightening (create, lower minutes without dropping apps, add apps) is immediate and keeps the anchor. Loosening (raise minutes, drop any app even if lowering minutes, delete, or change reset time while limits exist) is allowed during a **10m grace** after the anchor (no extension) or after a **7-day cooldown** (resets anchor). Clock rollback (`now < anchor`) stays locked. Per-limit anchors live in SwiftData; the reset-time anchor persists in Keychain.

## Prevent App Deletion and Emergency Unblock

- **Prevent App Deletion (`denyAppRemoval`):** Enforced by **Apple's `application.denyAppRemoval`** (blocks uninstalling any app). Standalone Home toggle (global key to disable); unlinked from `Block All` by default (`blockAllPreventsAppDelete == false`). When linked in Settings, `Block All` turns it on, permanent `Unblock All` turns it off, and a timed `Unblock All` lifts it unless re-enabled after `startDate`. Emptying App Select during a timed `Unblock All` lifts `Block All`-owned Prevent App Deletion (preserving separately enabled Prevent App Deletion); emptying App Select without a timed `Unblock All` keeps Prevent App Deletion on until disabled with a global key.
- **Emergency Unblock:** Default/max **3 uses**, each replenishing independently after a rolling 6-month (`180`-day) window, merged with Keychain (`AfterFirstUnlockThisDeviceOnly`) across reinstalls. Discards all timed unblocks, disables all schedules, overrides daily limits for today (keeping monitoring armed), and clears all default-store restrictions (including Adult Content and Prevent App Deletion). If `shields.lock` is unavailable, Emergency Unblock fails with an alert without spending a use or clearing restrictions.

## Extensions, widgets, Shortcuts, and Live Activities

- **App Group (`group.com.normalengineering.block`):** Extensions never open SwiftData; shared state uses `SharedStore`/`WidgetSharedStore` serialized by `shields.lock` (`flock`). `NormalWidget` has no FamilyControls entitlement.
- **`NormalMonitor` & `NormalShield`:** Monitor reconciles the default store on callbacks (pruning expired timed unblocks and recomputing cached group widget block statuses under `shields.lock` without stopping `reblockHeartbeat`), reloads widget timelines when shields, timed unblocks, or widget statuses change (or on timed-unblock or schedule callbacks), and enforces/repairs daily limits (skipping main-store reconcile during heartbeat repair). Shield is `ShieldConfigurationDataSource` only (iOS renders UI using Normal's copy, distinguishing `reachedUsageLimits()` from key-blocked items; Custom Websites use browser restriction pages).
- **Widgets, Controls, Shortcuts, Live Activities:** `WidgetSync` writes group metadata, group selection snapshots, and cached widget statuses under `shields.lock` when groups, keys, statuses, or Custom Websites change, or when returning to the foreground (retrying after 5s while Normal is open if the lock is unavailable; Shortcuts still reload timelines after reconciled changes even if the follow-up metadata sync hits a lock failure). Control Center block controls validate onboarding, Screen Time auth, and a usable global key; group widgets reload `.after(end)` for group timers. Unblock Shortcuts run silently in the background **only** for Location + Always/Precise + non-ask duration; otherwise hand off via `UnlockRequestInbox` (120s TTL). Live Activities run in-app via `ActivityKit` (`NormalMonitor` cannot update them), flipping locally to `"Blocked"` via `TimelineView`/`staleDate` with a non-launching Dismiss intent.

## Apple Screen Time constraints

| Constraint | Value | How Normal handles it |
|---|---|---|
| `ManagedSettings` items | 50 per property (app-wide union across stores) | Apps, picker websites, categories, custom domains, and hidden apps each cap at 50 across the deduplicated union of the main and `.dailyLimits` stores (51 silently fails both stores open; single-store writes of 51 fail silently). Currently warns at 50+ combined items: App Select counts main selection + enabled custom domains; daily-limit editor counts main selection + all daily limits |
| `DeviceActivityCenter` monitors | 20 active (app-wide) | `reblockHeartbeat` uses 1 shared slot (registered ahead of schedules) and all daily limits share 1 `usageLimits_daily` slot (not pre-reserved); timed unblocks/schedules fall back to the 30m heartbeat with a warning (timed unblocks fail closed without heartbeat); daily limits cannot fall back to the heartbeat and turn off with an error banner if all 20 slots are full |
| `DeviceActivitySchedule` minimum | 15 minutes | Floors timed unblocks (`15m + 1s` registered window) and schedules (exact `15m` registered window) to 15m |
| Repeating daily schedule span | 24 hours max | Caps the registered `DeviceActivitySchedule` window for 24h schedules at `23h 59m 59s` (`86,399 s`); resolver uses the full 24h |
| `DeviceActivityEvent` threshold / warning | 5m min / 3m warning | Enforces 5m daily limit floor; pins warning below minimum |
| Live Activity lifetime | 8 hours (`ActivityKit`) | Warns on >8h durations; re-blocking still fires on schedule |
| `FamilyActivityPicker` tokens | Opaque per edit | Warns before edits; marks affected Groups/Schedules `needsSync` |
| `shields.lock` unavailable | `EPERM`/`EACCES` or `open`/`flock` error | Skips reconciliation and keeps current shields unchanged; manual actions fail with an alert without retrying, while the app retries expired timer cleanup and fresh-install resets, and `NormalMonitor` tries again at its next callback |

## Examples

Unless noted otherwise, all examples below use this shared setup:

- **Selected Apps:** Instagram, TikTok, YouTube, Chess, Mail (Mail is not in any group)
- **Groups:** **Social** (Instagram, TikTok), **Video** (TikTok, YouTube), **Games** (Chess)
- **Schedules:**
  - **Work** (timed block): blocks YouTube, 9:00 AM–5:00 PM
  - **Lunch** (timed unblock): unblocks YouTube, 12:00 PM–1:00 PM
  - **Bedtime** (permanent block): blocks Social, starts at 9:00 PM
- **Max Daily Limits:** 30m limit on Instagram and Netflix (Netflix is not in Selected Apps)

### Timed unblocks

- **Timed `Unblock All` vs. group timed unblock:** Social, Games, and Mail are blocked manually, and Work is blocking YouTube.
  - **Timed `Unblock All` (15m):** All five apps (Instagram, TikTok, YouTube, Chess, and Mail) unblock for 15 minutes, then re-block. This includes Mail (not in any group) and YouTube (blocked only by Work).
  - **Timed Social group unblock (15m):** Only Instagram and TikTok unblock for 15 minutes, then re-block. YouTube, Chess, and Mail stay blocked.
- **Timed unblock before a later block schedule:**
  - **8:50 PM:** You start a 15m timed unblock for Social (ends at 9:05 PM). Instagram and TikTok unblock.
  - **9:00 PM:** Bedtime starts. Instagram and TikTok stay unblocked because the timer is still active.
  - **9:05 PM:** The timer ends, and Bedtime blocks Instagram and TikTok right away.
- **Timed unblock before a later unblock schedule:** Social and Video start blocked (Work is also blocking YouTube).
  - **11:50 AM:** You start a 15m timed unblock for Video (ends at 12:05 PM). TikTok and YouTube unblock.
  - **12:00 PM:** Lunch starts for YouTube.
  - **12:05 PM:** The Video timer ends. TikTok re-blocks. YouTube stays unblocked until 1:00 PM because Lunch started at 12:00 PM, then re-blocks at 1:00 PM.
- **Manual override during a timed `Unblock All`:**
  - **10:00 AM:** Games (Chess) and Mail are blocked, and Social is unblocked. You start a 30m timed `Unblock All` (ends at 10:30 AM). Chess and Mail unblock.
  - **10:10 AM:** You manually block Social. Instagram and TikTok block right away. Chess and Mail stay unblocked.
  - **10:30 AM:** The timer ends. Chess and Mail re-block. Instagram and TikTok stay blocked.
- **Overlapping group timers:** Social and Video both start blocked.
  - **Nested timers:** Social starts a 1h timer at 10:00 AM, and Video starts a 15m timer at 10:00 AM. At 10:15 AM, YouTube re-blocks, while TikTok stays unblocked until 11:00 AM.
  - **Staggered timers:** Social starts a 15m timer at 10:00 AM, and Video starts a 15m timer at 10:07 AM. At 10:15 AM, Instagram re-blocks, while TikTok stays unblocked until 10:22 AM.
- **Editing App Select during a timed `Unblock All`:** Suppose Selected Apps starts without YouTube (Instagram, TikTok, Chess, and Mail are all blocked).
  - **10:00 AM:** You start a 30m timed `Unblock All` (ends at 10:30 AM). All four apps unblock.
  - **10:10 AM:** You open App Select, remove Chess, and add YouTube. All five apps stay unblocked while the timer runs.
  - **10:30 AM:** The timer ends. Instagram, TikTok, Mail, and YouTube block. Chess stays unblocked because you removed it.
- **Main-selection removals, token rotation, and re-adding:** Suppose Work (9:00 AM–5:00 PM) covers only YouTube.
  - **Confirmed removal & re-add:** You start a timed unblock during Work, remove only YouTube from App Select so Work stops covering YouTube, and let the timer end. If you later add YouTube back to App Select while Work is still running, Work blocks YouTube right away. (After a manual change made since Work started, YouTube stays unblocked until Work's next start; for a permanent schedule like Bedtime, re-adding after the timer ends waits for its next start.)
  - **Token rotation (unconfirmed removal):** If iOS rotates tokens when you edit App Select during a group timed unblock (neither emptying apps nor producing a pure subset), removed items stay in stored schedules and active group timers until you re-select them, and re-block when the group timer ends.
  - **Emptying App Select with Prevent App Deletion:** Emptying App Select during a timed `Unblock All` cancels timers (all timers when the app/web/category selection is emptied; only the main timer and website-only group timers on a domain-only transition when App Select already has no apps) and lifts `Block All`-owned Prevent App Deletion (keeping separately enabled Prevent App Deletion on). Emptying App Select without a timed `Unblock All` (for example, while all apps are lifted by a group timer or unblock schedule) cancels matching active group timers (keeping app-only group blocks and timers on domain-only transitions) but keeps Prevent App Deletion on until disabled with a global key.

### Schedules and manual state

- **Permanent unblock before a later block schedule:**
  - **8:50 PM:** You run a permanent unblock for Social. Instagram and TikTok unblock.
  - **9:00 PM:** Bedtime starts and blocks Instagram and TikTok right away.
- **Unblock schedule lifting a manual block, and manually re-blocking during it:**
  - **8:00 AM:** You tap `Block All`. All five apps block.
  - **12:00 PM:** Lunch starts and unblocks YouTube. The other four apps stay blocked.
  - **1:00 PM (no manual action):** Lunch ends, and YouTube re-blocks.
  - **12:30 PM (manual block instead):** If you manually block Video at 12:30 PM, YouTube blocks right away and stays blocked for the rest of today's Lunch window (Lunch unblocks it again at 12:00 PM the next day).
- **Permanent `Unblock All` during a running schedule, then renaming vs. editing:**
  - **9:00 AM:** Work (9:00 AM–5:00 PM) blocks YouTube.
  - **10:00 AM:** You run a permanent `Unblock All`. YouTube stays unblocked for the rest of today's window (re-blocking at 9:00 AM the next day).
  - **11:00 AM (rename):** Renaming Work keeps YouTube unblocked.
  - **11:00 AM (rule edit):** Changing Work's end time to 6:00 PM bumps `activatedAt` to 11:00 AM, so YouTube blocks right away.
- **Overlapping block and unblock schedules:** Work (9:00 AM–5:00 PM block) and Lunch (12:00 PM–1:00 PM unblock) both cover YouTube.
  - **9:00 AM–12:00 PM:** Work blocks YouTube.
  - **12:00 PM–1:00 PM:** Lunch overtakes Work and unblocks YouTube.
  - **1:00 PM–5:00 PM:** Lunch ends, and Work resumes blocking YouTube.
- **Timed vs. Permanent schedules:** Work (timed block) returns YouTube to its prior state at 5:00 PM, and Lunch (timed unblock) returns YouTube to its prior state at 1:00 PM. Bedtime (permanent block) keeps Social blocked after 9:00 PM until you unblock with a key or a later unblock schedule runs.
- **Midnight wrap and DST:** A Tuesday 22:00–02:00 block schedule stays active at Wednesday 01:00 because its start day is Tuesday. A 23:00–07:00 schedule that crosses a DST clock change still ends at 07:00 local time.

### Groups, websites, and editing while blocked

- **Shared apps across groups (last-write-wins):** Social and Video both include TikTok. You block Social, then unblock Video. Instagram stays blocked, and TikTok and YouTube are unblocked.
- **Editing while one group is blocked:** Social is blocked, and Games is unblocked. Because `activeShieldCount() > 0`, even Games opens read-only until you unblock Social. You can still set a default duration for Games or add a Custom Website in App Select, though you cannot add it to any group or schedule.
- **Editing while only a Max Daily Limit is blocking:** Instagram and Netflix hit their 30m daily limit, and nothing is blocked in the default store. Because `activeShieldCount() == 0`, App Select, Groups, Schedules, and Keys stay editable. Editing the daily limit itself still follows its 10m grace and 7-day cooldown policy.
- **Adult Websites and Custom Websites:** `reddit.com` is blocked in Custom Websites, and `Block Adult Websites` is on.
  - **Turn off `Block Adult Websites` with a global key:** `reddit.com` stays blocked.
  - **Tap `Unblock All` instead:** `reddit.com` unblocks, and adult websites stay blocked.

### Keys

- **Global keys vs. group keys (separate storage and deletion):** You register the same NFC tag as a global key and as a Social group key.
  - **When unblocked:** You can delete the Social group key (even if it is Social's only group key), and your global key stays untouched because they are stored separately. You still cannot delete your last global key.
  - **When anything is blocked in the default store:** Deleting both global keys and group keys is disabled until all default-store blocks (apps, websites, categories, and custom domains) are unblocked.
- **Unblock Radius vs. Block Radius:** You add Home and Office zones.
  - **Unblock Radius:** You can unblock inside Home or inside Office.
  - **Block Radius:** You can unblock only when outside both Home and Office.
- **Background Shortcut certainty:** You stand 20 m inside an Unblock Radius, and GPS reports 30 m accuracy. Because `-20 + 30 > 0`, the location is uncertain, so a background Shortcut keeps waiting for a tighter fix instead of unblocking.

### Max Daily Limits, App Deletion, and Emergency Unblock

- **Store precedence over `Unblock All`:** Instagram and Netflix reach their shared 30m Max Daily Limit (even though Netflix is not in Selected Apps), and all five Selected Apps are blocked in the default store. You scan a global key and tap `Unblock All`. TikTok, YouTube, Chess, and Mail unblock. Instagram and Netflix stay blocked until the daily reset or Emergency Unblock.
- **Day 1 vs. Day 2+ metering:** You use Netflix for 25 minutes in the morning, then create a 30m daily limit for Netflix at 2:00 PM.
  - **Day 1:** Normal counts only usage after 2:00 PM, so you still get 30 minutes today.
  - **Day 2+:** All usage after the daily reset counts, even if iOS re-registers the limit mid-day.
- **10m grace vs. 7-day cooldown:** At 1:00 PM, you create the 30m daily limit for Instagram and Netflix.
  - **1:05 PM (10m grace):** You can raise it to 45m or delete it.
  - **1:15 PM (7-day cooldown):** Raising it, deleting it, or removing Netflix (even while lowering to 20m) is blocked for 7 days. Lowering it to 20m or adding YouTube works right away and keeps the same 7-day end date.
- **Prevent App Deletion linked to `Block All`:** `Prevent App Deletion on Block All` is on in Settings. You tap `Block All`, then start a 10:00–10:30 AM timed `Unblock All`.
  - **10:00 AM:** Prevent App Deletion lifts while the timer runs.
  - **10:10 AM:** You manually turn Prevent App Deletion back on. It stays on now and after 10:30 AM.
- **Emergency Unblock rolling window:** You use Emergency Unblock on day 0 and day 90. Those two uses return separately on day 180 and day 270.
