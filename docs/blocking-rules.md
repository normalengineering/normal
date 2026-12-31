# Blocking Rules

Expected behavior, precedence, and invariants for Normal's blocking engine, keys, schedules, daily limits, and Screen Time extensions. Read this before changing blocking logic, models, intents, or extensions. Any PR that adds or changes behavior or rules covered here must call it out explicitly with reasoning in the PR and update this doc accordingly in the same PR. See [Examples](#examples) for worked scenarios.

## Core principles

- **Opt-in to use distractions.** Once blocked (manually or by a block schedule), apps stay blocked until intentionally unblocked with a key or a preset schedule.
  - Adding apps, custom websites, groups, or schedules does not block them right away, so you can finish setting them up before blocking.
  - Exception: **Max Daily Limits** work standalone without keys. Key blocking (opt-in unblocks) is the intended default, with Max Daily Limits as a backup layer for extra strictness. Normal encourages pairing them, but does not enforce it.
- **Tighten freely, prove to weaken.** Blocking and enabling Adult Content or Prevent App Deletion require a usable global key on the device. They do not require verification. Users can add websites and set stricter Max Daily Limits without a key. To weaken a restriction, use a scoped key, unblock all apps to edit, wait for a daily-limit cooldown or use Emergency Unblock.
- **Verify a key to unblock.** Use an NFC tag, a QR code, a barcode or a location. With a Key also accepts a valid global key session for saving a new App Select list. The user does not have to verify again if a block starts during the session. A preset schedule or Emergency Unblock can lift a block without a key.
- **Fail closed.** When something fails or ties, keep apps blocked: exact timestamp ties go to **Block**; at iOS's 20-activity cap, timed unblocks require `reblockHeartbeat` to be running. If acquiring `shields.lock` fails (such as a missing App Group container, `EPERM`/`EACCES` while locked or file-descriptor errors), reconciliation is skipped and current shields stay unchanged (including an expired timer remaining unblocked until the lock succeeds); manual actions (blocking, unblocking, restriction toggles, active-timer edits, deleting a group with an active timer, and Emergency Unblock) are rejected with an alert and not retried.
- **Never trap a user without a key.** Even `.tighten` (blocking) refuses to run if no usable global key exists on the device (e.g., NFC-only on iPad, or group keys without a global key), and the last global key cannot be deleted. If this device supports a global key, keep at least one supported global key.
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

- A legacy website alias and its canonical spelling share the latest manual action. Match them when checking schedules, choosing sites, adding a site and narrowing group timers. Block wins a tie. Keep the schedule history for saved sites while Custom Websites is off. Turning it back on preserves explicit unblocks and does not restore old manual blocks.
- Only transfer a Block All action to replacement tokens when the saved state identifies it. Before adding a website during a break, recover any older blocks from the original timer. A site added to the timer cannot serve as evidence of an earlier block. An old permanent Unblock All can leave individual apps blocked. These blocks cannot transfer to new items. A new Block All establishes the baseline.

- When an app or website goes missing, remove any preserved effects of the invalidated schedule, even if the user already turned it off. Keep other schedules’ effects. An edit to Lunch cannot hide an earlier block once Lunch is invalidated. Combine results from deleted schedules into one latest action per item. Finish interrupted changes and turn off stale rules when Normal opens or becomes active. Check saved changes before applying a new block or group unblock. A rejected edit must leave repaired switches off. Use the saved App Select list and Custom Websites switch. Reordering schedules and making a disabled copy leave the monitor’s rules alone.
- On an upgrade from v1.5 or earlier, keep any real shields and independent timers. If storage was unavailable at launch, read the old schedules before the first successful registration or selection save replaces them. Keep an inferred block from an old timed unblock only for items that remain in App Select, even if the first action is deleting or editing that schedule. Before starting a timed break or refreshing timers for a Shortcut, finish any missed repair against the saved list. Turn off a stale schedule even during an active unblock. If the repair fails, refuse the new break and retry on the next attempt. Keep processing existing expirations. If recovery or a shield refresh fails, the Shortcut reports failure so it cannot present an old status as current. Before saving a changed selection, discard inferred blocks for missing items and effects of schedules that were already out of sync. Confirm surviving inferences only after the save succeeds. If the app stops between saves, restoring an item must not revive an old block or unblock. If Custom Websites is off, discard inferred website blocks so they cannot return when the feature is turned on.
- Saving a group or schedule while Custom Websites is off keeps its sites, even when re-selecting apps. Validate them again when the feature turns on.

- **Main selection (`SelectedApps`):** Master pool for `Block All`, `Groups`, and `Schedules`. If the default store blocks items but none match App Select, Home offers permanent `Unblock All` with a global key. This clears all timers. It works even if App Select is empty. If only Prevent App Deletion remains on, Home shows its own key-protected switch.
- Keep a temporary copy of the intended App Select edit in private Application Support until timers and shields reflect the saved list. At launch and foreground registration, finish only an edit that matches the saved list and website setting. For an ordinary edit, narrow breaks without extending or restarting them. Only recovery uses the original edit time as a cutoff. For a verified save that unblocks everything, use the saved actions and timers to identify which ones to clear, even if the clock moves back. A clock correction can change the start again during recovery. Match every timer field except the start. A replacement has its own ID even when its deadline is the same. Keep later manual actions, timers and valid schedules. A recovered group break cannot turn into Block All. Normal cannot update the monitor’s old copy while the app is stopped.
- **Interrupted group changes.** Save the group and any key deletions together. If Normal stops before updating a block or break, check the saved group when Normal next runs. Finish only a matching edit or deletion. If cleanup fails, pause edits and retry while Normal is active. Emergency Unblock fails until cleanup succeeds. A failed attempt does not use up an Emergency Unblock. Update the block before narrowing the break so an interruption cannot make removed items block early. If the edited break has expired, apply the current blocks before removing its timer and stopping its monitor. When a saved change cancels a running break, remove the permission immediately. Keep its monitor until the remaining blocks apply. Then free the monitor even if the timer was already removed. Keep any newer block or replacement timer and its monitor. The monitor can use the previous list until Normal runs again.
- **Groups:** Block/unblock subsets of main selection (including website-only selections when Custom Websites is enabled) independently, with optional group keys, group timed unblocks, and per-group default duration/key. Requires ≥1 global key to create, edit, re-select, or delete groups (and a usable global key on the device to block). Without a global key, existing groups open read-only; default duration and key stay editable, and group keys stay deletable when unblocked.
- **Manual group blocks.** Keep the time and items for each group you block. A group break also lifts earlier blocks on shared items. Blocking Social again does not erase a Block All or another group's block. Permanently unblocking an item removes it from every group block. Removing it from App Select also clears those blocks. Block All and permanent Unblock All replace all group blocks. Keep older blocks with no recorded group as individual blocks. If a Shortcut blocks a group before the first launch after an upgrade, restore the old break items before canceling that timer. Never guess which group set the original block.
- **Opaque tokens & `needsSync`:** Apple owns `FamilyActivityPicker` and issues opaque privacy tokens per edit (Normal never sees app names or bundle IDs). An app, category, picked website or enabled custom website missing from App Select disables the entire affected schedule on save or foreground registration. Keep its selection for repair. Stop monitoring and remove its block or unblock immediately, for both timed and permanent schedules. Do not preserve its applied state as a manual action. Other schedules, manual actions and timers still apply. Restoring the list or re-selecting items never turns a schedule on. If an earlier repair could not save, check the old selection before accepting a restored item, repair or deletion. Only show “Schedule off” once the saved switch is off. Use the normal switch. Ignore custom websites while the feature is off. Affected groups need re-selection. The card, links, Shortcuts and Control Center check the current App Select list before blocking a group. Reject stale or missing selections before cancelling a timer. A link opens the Groups tab for repair. A website-only group cannot block while Custom Websites is off. Turn it on in Settings first.
- **Custom Websites:** Blocklist-only (no allowlist), enforced by **Apple's `webContent.blockedByFilter`** (native browser restriction page, not `NormalShield`). Domains are normalized (lowercased, scheme/path/query/fragment/userinfo/port and repeated leading `www.` labels stripped, valid multi-label domain). With Custom Websites on, you can add a site while blocked. It stays open until the next Block All or a rule blocks it. If you add it during a timed Unblock All that paused a manual Block All, it blocks when that break ends. Turning saved sites back on does not count as adding them. Removing a site or changing the switch requires a clear main store.

## Editing while blocked

When Normal opens or becomes active, check saved edits, timers and schedules. If this fails, show “Checking your blocks…” and retry every five seconds while active. Keep affected forms read-only until the check succeeds. Keep With a Key on. Cancel any key check to start editing or turn off With a Key. A late scan cannot complete that request after recovery. Never replay a rejected action or use Save to retry a failed foreground check. The first usable global key, existing block and unblock controls and Emergency Unblock keep their own checks. Daily limits are independent.

For example, Normal saved a 9 AM Instagram block but stopped before applying it. At 10 AM, the first check fails. The user can read a group while Normal retries. When the check succeeds, Instagram blocks and the group stays read-only. If a break still covers all blocked apps, the usual editing rules apply.

When saving, deleting or toggling a schedule, check edit access again under the shared lock after resolving the current window. This protects a block that starts while the edit is waiting. Apply the same check before creating a group, changing its selection or deleting the group and its keys. A valid edit can re-block an item when its break no longer covers it. Foreground repair and Emergency Unblock can still turn schedules off.

- **App Select by default.** Refresh the main store when App Select appears. This clears an ended schedule even if its callback is late. Refresh and check the shields before presenting the picker, after confirmation and under the shared lock when saving. A break permits edits whenever no item is blocked. A partial break cannot bypass another block. Saving removes manual and preserved blocks for removed items. Emptying the list ends the main timer and releases only Prevent App Deletion set by Block All.
- **App Select with a verified global key.** In With a Key mode, an active verified session lets the user open the main picker even while blocked. Warn before opening it. Recheck access on save. Opening, canceling, making no change or failing to save leaves blocks and breaks alone. Saving a changed list performs permanent Unblock All in the main store so old app identifiers cannot leave a block behind. End main and group breaks. Disable affected schedules and flag groups for repair. Valid schedules can run at their next start. If the clock moves back, an earlier activation or a wait set during an upgrade must not override the save or delay the next start. For example, if Normal enabled or restored Work at 9:10 AM before the clock changed, a verified save at 8:55 AM still lets Work start at 9 AM. Max Daily Limits, Adult Content and independent Prevent App Deletion stay in effect.
- **Website changes.** Adding a website must preserve every existing item. Changing Enable Custom Websites in either direction requires a clear main store. Turning it off clears manual website blocks and hides domains from enforcement. Keep explicit unblocks so switching websites back on cannot revive an older schedule block. Keep websites on the schedule so they can be validated again when the setting is enabled.
- **Edit Protection:** Default to When All Apps Unblocked. With a Key adds verification with a usable global key. Offer it only when the device supports a registered global key. Verifying the key starts a timed or permanent session and leaves all blocks in place. End the session with Block Editing. Emergency Unblock grants a permanent recovery session in With a Key mode. Recovery and older permanent sessions only permit App Select edits while the main store is clear. Verify a global key to edit over a block. Clear any old edit session before enabling With a Key.
- When **Edit Protection** opens, refresh schedules and timers. If this refresh fails, the screen can still show the last known blocks.
- To return to **When All Apps Unblocked**, check that the main store is clear under the shared lock. Skip the key prompt during an active edit session or if no global key works on this device. Otherwise, verify a global key and check the store again. Keep With a Key on if a block is active at the final check. A block that starts and ends during verification does not prevent the change. End the session only after saving. If Normal cannot check the store during the requested change or cannot save, keep the previous setting and show “Couldn't Save”.
- **Expiry and recovery:** Check the deadline on each action, including save, on foreground and when the system clock changes. Once Normal observes expiry it clears the stored session. Moving the clock back before Normal observes expiry can prolong a session, including access to the verified picker. If the device cannot use any registered global key, use the default rule until there is a usable key. Permissions do not affect key support.
- **Other editors.** Removing Custom Websites, changing the website switch, editing groups or schedules and changing keys still require a clear main store, even with a verified session. Groups and schedules require a registered global key in both modes. The first usable global key can be added for recovery. Existing groups, schedules and keys stay readable. A live main block closes every selection picker except the verified main picker. After the monitor updates shields, it signals the app to read the main store again so an open picker can close without another tap. The signal carries no selection or permission data. Recheck access before saving a draft.
- **Allowed while blocked.** Adding Custom Websites in App Select (not in Groups or Schedules), reordering Groups, Schedules, and Keys (order never affects blocking), changing a group's `Default Duration`/`Default Key`, and non-weakening Settings (Unblock Durations, app defaults, Hide Blocked Apps, Prevent App Deletion on Block All, Skip Block Without Key Confirmation, Live Activity, Appearance).
- **Separate gates:** `Block Adult Websites` and `Prevent App Deletion` use `KeyProtectedToggle` (global key to disable); Max Daily Limits use the time-locked policy below.

## Keys and verification

- **Global (main) keys (`groupID == nil`, Keys tab):** Work everywhere, including **every group**, even groups with their own group keys. Deletable when unblocked, except you cannot delete the last global key or the last one this device supports. Global location keys can only be deleted from the Keys tab, never from a group's location picker.
- **Group keys (`groupID != nil`):** Unblock only their own group; never replace global keys or satisfy global actions. Stored separately from global keys (even if the same physical tag, code, or location is registered for both), so deleting a group key never affects global keys. Deletable when unblocked (including the last key in a group); deleting a group deletes its keys. If saving an edit or deletion fails, keep the original group, keys, and break.
- **Storage & immutability:** NFC/QR/Barcode values are salted PBKDF2-HMAC-SHA256 hashes (100,000 rounds, 16-byte salt), never plaintext. Only a key's name can be edited after creation.
- **NFC Tag:** Identified by tag UID (not payload). Reject unsupported tags, 4-byte random UIDs (`0x08` prefix), and ICAO MRTD passports. Excluded on devices without NFC (e.g., iPad).
- **QR Code / Barcode:** Supports QR and standard 1D/2D barcodes. Not auto-selected as an in-app default (avoids unexpected camera popups), though explicit Widget/Shortcut requests can open it directly.
- **Location:**
  - **Unblock Radius** (inside *any* zone; elsewhere denied) vs. **Block Radius** (outside *all* zones; inside any zone denied).
  - **Mutually exclusive app-wide** (across global and group keys; delete all location keys to switch): mixing both modes is ambiguous because areas outside the zones cannot be both denied (Unblock Radius) and allowed (Block Radius).
  - Reject software-simulated fixes, fixes >30s old or >5s in the future, and negative accuracy. In-app checks `distance <= radius` (accepts ≤30s cache). Background (Shortcuts) requires Always + Precise Location, no cache, `horizontalAccuracy <= 100 m`, and accuracy-bounded certainty (`nearestEdge + accuracy <= 0` inside; `nearestEdge - accuracy > 0` outside) within 15s (short-circuiting if unreachable at 35 m/s).
- **Flows:** `.tighten` requires a usable global key on the device and shows the picker with **Block without key** bypass (confirmed unless `skipBlockWithoutKeyConfirmation` is on). `.weaken` forbids bypass and auto-selects in order: `requestedKeyType` → `defaultKeyType` (if NFC/Location) → sole available type (if NFC/Location) → picker.

## Timed unblocks

- **First break after an upgrade.** If Normal has no saved manual block history, recover it from the current blocks, timers and schedules before starting a new break. Otherwise the new timer could make an app look blocked when it was open. If recovery fails, leave the old timers and their monitors alone.
- **Blocks set during an older break.** Keep any restrictions that are back on, including Prevent App Deletion. Match sites by normalized name, so `news.com` and `www.news.com` count as one site. An earlier unblock schedule cannot undo the block at expiry. A new break or a later schedule start still applies. If recovery runs late, honor schedules that started after expiry. Use the start of an older permanent schedule to order actions when it has no saved activation date.
- **Clock changes before recovery.** If an old break appears to start at or after recovery, place its start just before recovery. Keep the original deadline. Read the corrected timer before saving an edit. If the old start comes back, use the correction in manual history for that break only. A failed replacement keeps it. A new break has its own ID even if its start and deadline match.
- **Replacing a break:** If the old break has expired, apply the due restrictions before reusing its monitor. Before changing a running expiry monitor, ensure the heartbeat can cover it. If this fails, keep the original break and monitor. Replace a monitor under its existing name. If iOS reports the activity limit and the heartbeat is active, accept the new deadline and warn that the break may end late. If the restart fails, restore the original schedule, even for a timer with no saved start date. If iOS refuses restoration too, blocks return on the next successful refresh after expiry. The heartbeat runs every 30 minutes, but callback or storage delays can extend the break further.
- **Durations:** 15m (`900 s`) to 23h 55m (`86,100 s`) in 5m steps; 4 presets (`15m`, `30m`, `1h`, `4h`), 1–8 customizable in Settings (deleting the default clears it to ask). Cascade: explicit request → group override (`.none` asks, `.value` if saved, `.appDefault` inherits) → app default → ask.
- **`Unblock All` vs. group & overlap:** Starting a timed `Unblock All` (main timer) or running a permanent `Unblock All` cancels all active timers; `Block All` clears all timers; `Block Group`, permanent group unblock, and deleting a group cancel only that group's timer (deleting a group reconciles shields right away). Multiple groups can run concurrently. Pure-subset groups already unblocked show `.none` (`Unblocked`) so no second timer can start. On partially overlapping groups, expired timers simply drop their unblock claim, so **the longest active timer wins** for shared apps.
- **Expiry & edits:** iOS wakes `NormalMonitor` at interval end (1 slot per timer). The app, monitor and widget round break deadlines down to whole seconds, including those saved before v1.8. This lets a callback at the registered second end an older break. The start time keeps its original precision. The minimum registered window stays at `15m + 1s`. Expired timer records stay persisted (keeping `reblockHeartbeat` needed on sync, though registration itself can still fail) until reconciliation succeeds, and `ShieldReconciler.reconcile` prunes expired records atomically under `shields.lock` (the app retires `reblockHeartbeat`, never `NormalMonitor`).
- **Editing App Select during a break.** A timed Unblock All keeps its deadline while the list has items. During a timed Unblock All, new additions inherit an underlying manual Block All with its original date. A schedule alone cannot create a lasting manual block. Handle replacements separately for apps, categories and picked websites. When items of one kind are removed and added together, only a removed item of that kind still covered by Block All can pass it to the replacements. A picked website cannot re-block a permanently unblocked app. A change between kinds counts as an addition. For example, replacing a category with individual apps during Lunch does not transfer the category block to those apps. Never move a group block to unrelated items. Narrow group timers to retained apps and sites. Keep the deadline for pending group blocks. Never convert a group or scheduled break to a global timer. A website-only edit leaves app timers intact.
- **Editing a group during a break.** Keep two lists. The break covers only the original items still in the group. The group's own manual block follows the edited list during its break or a timed Unblock All. Keep the original block time and deadline. Removing an item or deleting the group removes only that group's block. Apply all other rules to the removed items right away.
- A new member waits until that group's break ends. Another group or a schedule can still block it during the break. An earlier break on that item still applies. A later permanent release still wins. An edit cannot create a manual block for a group that had none. If a permanent schedule has released the whole group, its old block cannot transfer to new members. If only a schedule or another group’s break lets you edit, remove dropped members and leave new ones open.
- If every member changes, keep the deadline while the group's block still has items waiting. An empty break list never gives access to other items. End the countdown when both lists are empty. Cancel unreadable timers. Save the full edited list for widgets, including the new members.

## Schedules

- **Role & prerequisites:** Automate recurring block/unblock subsets (`Timed` window or `Permanent` trigger). Requires at least one app, website, category, or enabled Custom Website in App Select, ≥1 global key, `activeShieldCount() == 0`, ≥1 weekday, and ≥15m duration (timed). Each enabled schedule takes 1 repeating `DeviceActivityCenter` slot.
- **Viewing a schedule:** When the main store blocks edits, the schedule still shows its saved websites, including ones removed from App Select. Editing requires a registered global key. This check does not ask you to scan it.
- **Midnight wrap & DST:** `end <= start` wraps to the next day (the resolver uses the full 24h duration; only the registered `DeviceActivitySchedule` monitor window caps at `23h 59m 59s`). Weekdays match the **start day**. Timed ends use local wall-clock time across DST.
- **First starts after an upgrade.** If an old Unblock All has no date, a refresh keeps running schedules off. A start from iOS applies only to the matching legacy schedule. Keep a copy of that confirmed start in manual history until registration. If the schedule save is missing, restore that start before refreshing or registering the schedule. An edited rule cannot inherit the old start. If a permanent rule changed and the edit date is missing, wait for the next start after registration. Use the scheduled time, even if starts arrive out of order. A later unblock wins over an earlier block. Keep active breaks and later manual actions. If the schedule and manual history saves are interrupted, keep an explicit Block All or Unblock All even when it has the same time as the upgrade. Only an explicit Block All extends to a website added during the next break. If a block was already on and its date is unknown, keep it. A late permanent start counts on its scheduled day. An expired timed window stays off. Registering a schedule again or converting it to permanent does not restart a suppressed window.
- **Timed vs. Permanent & overlap:** Timed schedules apply only during `[start, end)` and revert afterward; Permanent schedules hold until superseded (new permanent schedules store the 15m minimum duration; existing and converted permanent schedules keep their stored duration, floored to 15m). Editing, disabling, or deleting a fired permanent schedule preserves its applied state until a later manual action or schedule start. Converting an active timed schedule to permanent with the same direction preserves the original action time for kept items. A newer manual override lasts until the next start. Removed items lose the old timed effect. Added items wait for the next start. Activating a timed unblock clears only unblocks previously applied by that schedule, including removed items. For a future window, keep the old unblock until the first start. If a callback is missed, apply the same change on the next reconciliation. Resolve the old window under the shared lock before editing, disabling or deleting the schedule. This lets the timed window end without erasing an unrelated schedule’s result. A preserved block returns when the window ends. On overlap, the **later-starting schedule overtakes** the earlier one for its duration (either direction) and reverts when the inner window ends; exact ties go to Block.
- **Interrupted schedule save:** Normal records the intended rule or deletion, the decision time and the schedule’s previous actions in a temporary file in the app’s private Application Support folder. If Normal cannot read the previous state or write the file, reject the edit. Apply the previous actions only after the new rule saves. Older installations start with no pending edit.
- **Recovery:** At launch or on a foreground retry, finish a change only if the saved switch and rules still match and the schedule is in sync. Finish a deletion only if the saved schedule is gone. Keep the original decision time so the next local start still counts. Apply recovered blocks even if the file cannot be removed. Wait for cleanup before opening App Select or saving another change to App Select or a schedule. This keeps an old file from restoring a block for an app the user removed.
- **Previous actions:** Restore missing actions at their original times. Respect newer manual choices. When a timed unblock starts, it ends that schedule’s earlier unblocks, including those for removed apps.
- **First start during an interrupted edit:** If a future timed unblock has earlier unblocks to keep, give the edit a unique ID. A protected App Group file holds only that ID and whether the app or monitor saw the first start. Record the start before removing earlier unblocks, even if a later refresh catches a missed start. Until then, the matching record lets Normal restore missing unblocks. After that, moving the clock back cannot restore them. Remove the private edit before clearing the shared ID and file. If Normal stops between these steps, finish cleanup under the shared lock after confirming the private edit is gone. An old start record must not prevent a new block. If Normal cannot remove a damaged edit file, keep checking until cleanup succeeds.
- **Missing or unavailable records:** For older edits with an already published timed unblock, or when the ID or record no longer matches, never recreate missing unblocks. Reject the edit if Normal cannot save the initial record. Retry a failed start write before changing restrictions. If Unblock All needs to clear blocks outside App Select, keep its timers until recovery and unblocking succeed.
- **Save, rename & heartbeat:** Enabling or changing a timed schedule's rules bumps `activatedAt = now`; a changed permanent rule waits for the next local start after the edit, including after travel and daylight saving changes; renaming (or reordering websites) never bumps `activatedAt` or clears manual overrides. Normal explicitly saves edited, deleted and disabled schedules so that relaunch uses the same rules. Emergency Unblock saves the disabled switches before spending a use. If Normal cannot acquire `shields.lock`, it leaves schedule changes, stored schedules and monitors untouched. Retry failed foreground checks while the app is active and check again on return. Register `reblockHeartbeat` before schedules so it claims a slot first; while `reblockHeartbeat` is active, overflowing schedules still save and run up to 30m late with a warning.

## Max Daily Limits

- **Scope & metering:** Independent of `SelectedApps` (no Custom Websites); items in one limit share a daily allowance (`5m`–`23h 55m`), no duplicate tokens across limits. **iOS meters usage via `DeviceActivityEvent`** (all limits share 1 `usageLimits_daily` slot) and wakes `NormalMonitor` at `3m` warning and threshold. Normal never reads raw totals.
- **Reset & callback defenses:** Shared daily reset time (default midnight, no rollover); `expiresAt` blocks clock-rollback refunds. Day-1 limits set `includesPastActivity = false` (counts only post-creation usage); day 2+ sets `true` (re-registration cannot refund usage). States advance monotonically (`.under → .warning → .reached`); drop impossible, overridden, unknown, or spurious start-grace (`10s`) callbacks. Heartbeat repairs dropped monitoring/events using content fingerprinting.
- **Time-locked edit policy:** Tightening (create, lower minutes without dropping apps, add apps) is immediate and keeps the anchor. Loosening (raise minutes, drop any app even if lowering minutes, delete, or change reset time while limits exist) is allowed during a **10m grace** after the anchor (no extension) or after a **7-day cooldown** (resets anchor). Clock rollback (`now < anchor`) stays locked. Per-limit anchors live in SwiftData; the reset-time anchor persists in Keychain.

## Prevent App Deletion and Emergency Unblock

- **Prevent App Deletion (`denyAppRemoval`):** Enforced by **Apple's `application.denyAppRemoval`** (blocks uninstalling any app). Standalone Home toggle (global key to disable); unlinked from `Block All` by default (`blockAllPreventsAppDelete == false`). When linked in Settings, `Block All` turns it on, permanent `Unblock All` turns it off, and a timed `Unblock All` lifts it unless re-enabled after `startDate`.
- **Emergency Unblock:** Default/max **3 uses**, each replenishing independently after a rolling 6-month (`180`-day) window, merged with Keychain (`AfterFirstUnlockThisDeviceOnly`) across reinstalls. Discards all timed unblocks, disables all schedules, overrides daily limits for today (keeping monitoring armed), and clears all default-store restrictions (including Adult Content and Prevent App Deletion). Finish pending schedule and App Select changes before spending a use. Otherwise a saved edit can restore a block after a clock change. If Normal cannot acquire `shields.lock` or finish recovery, show the retry alert. Do not clear restrictions or spend a use.

## Extensions, widgets, Shortcuts, and Live Activities

### What you see

- **Group widget.** During a group break, the countdown continues if only some items are blocked. If all are blocked, **Unblock** replaces it. The widget requests a refresh when the countdown ends.
- **Block screen.** iOS uses [`NormalShield`](../NormalShield/ShieldConfigurationExtension.swift) to explain whether you reached a daily limit or need a key. Custom Websites use the browser's restriction page.
- **Live Activity.** Renaming a group updates the title. The [countdown](../NormalWidget/TimedUnblockLiveActivity.swift) switches to **Blocked** when the break ends. **Dismiss** works without opening Normal.

### Control Center and Shortcuts

- Blocking from Control Center requires completed setup, Screen Time access, and a usable global key.
- An Unblock Shortcut can run silently only with a Location key, **Always** location access, **Precise Location**, and a duration other than **Ask**. Otherwise, [continue in Normal](../Normal/Services/UnlockRequestInbox.swift) within 2 minutes.

<details>
<summary>How background updates and retries work</summary>

Extensions use the App Group `group.com.normalengineering.block` without opening SwiftData. [`shields.lock`](../Shared/SharedFileLock.swift) prevents simultaneous writes. `NormalWidget` has no Family Controls entitlement.

- On Screen Time events, [`NormalMonitor`](../NormalMonitor/NormalMonitor.swift) updates the main store and removes expired timers. Group statuses reflect the main store's actual blocks.
- The monitor requests widget refreshes for timer and schedule events and changes to blocks, timers, or statuses.
- The app manages `reblockHeartbeat`. The monitor enforces daily limits and skips main-store updates during heartbeat repairs.
- [`WidgetSync`](../Normal/Services/WidgetSync.swift) saves group details, items, and statuses when Normal resumes or groups, keys, blocks, or Custom Websites change. If the lock is unavailable, Normal requests one refresh and retries the save every 5 seconds while open.
- Keep the full group list when available. If it is missing after an upgrade, save the items from the group timer before an interrupted App Select edit removes any. Normal uses that list to update the group status even if the timer expires, is canceled, or is replaced by Unblock All. Without either list, the widget may stay out of date until the next sync.
- Unblock Shortcuts refresh widgets whenever initial checks change timers or statuses. If a Shortcut cannot read groups or keys or acquire the lock afterward, it refreshes widgets with saved data.
- Only [the app](../Normal/Services/LiveActivityManager.swift) can update Live Activities.

</details>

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
| `shields.lock` unavailable | Missing App Group container, `EPERM`/`EACCES` or `open`/`flock` error | Skips reconciliation and keeps current shields unchanged; manual actions fail with an alert without retrying, while the app retries foreground checks, expired timer cleanup and fresh-install resets, and `NormalMonitor` tries again at its next callback |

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

- **Rename a group during a break.** Only Social is blocked. You replace a 15-minute break with a 30-minute break, then rename Social to Friends. The running Live Activity shows Friends and the end time of the 30-minute break. Renaming the group does not restart a dismissed activity.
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
- **Changing Social during a break.** Work is off. The only block in the main store is a manual block on Social. At 9 AM you take a 30-minute break from Social. The main store is now clear. At 9:10 you replace TikTok with YouTube in Social. At 9:30 Normal blocks Instagram and YouTube. TikTok stays open. If you use Block All and take the same break with Unblock All, Normal blocks every app still in App Select at 9:30, including TikTok.
- **Overlapping group timers:** Social and Video both start blocked.
  - **Nested timers:** Social starts a 1h timer at 10:00 AM, and Video starts a 15m timer at 10:00 AM. At 10:15 AM, YouTube re-blocks, while TikTok stays unblocked until 11:00 AM.
  - **Staggered timers:** Social starts a 15m timer at 10:00 AM, and Video starts a 15m timer at 10:07 AM. At 10:15 AM, Instagram re-blocks, while TikTok stays unblocked until 10:22 AM.
- **Editing App Select during a timed `Unblock All`:** Suppose you used Block All on Instagram, TikTok, Chess and Mail.
  - **10:00 AM:** You start a 30m timed `Unblock All` (ends at 10:30 AM). All four apps unblock.
  - **10:10 AM:** You open App Select, remove Chess, and add YouTube. All five apps stay unblocked while the timer runs.
  - **10:30 AM:** The timer ends. Instagram, TikTok, Mail, and YouTube block. Chess stays unblocked because you removed it.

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
- **Editing while only a Max Daily Limit is blocking in the default editing mode:** Instagram and Netflix hit their 30m daily limit, and nothing is blocked in the default store. Because `activeShieldCount() == 0`, App Select, Groups, Schedules, and Keys stay editable. Editing the daily limit itself still follows its 10m grace and 7-day cooldown policy.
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
