# Notification control on the watch — design

Purpose of this line of work: the wearer decides which phone notifications reach the watch, per
app, and when. Configured on the watch itself; no phone-side change required.

Written against `unadentified/una-kernel-public` at `9ccc726` (2026-12-16). This document is the
technical design; it does not describe behaviour that exists yet.

## What exists today

The watch is an ANCS client. `ClientANCS`/`ParserANCS` subscribe to iOS's Apple Notification
Center Service and request, per notification: `AppIdentifier` (32 bytes), title, subtitle,
message, category and action labels (`Software/Libs/Source/Components/External/BLE/Services/`).
`PhoneNotification` already carries `appId`.

One decision point exists — `Backend::onNotificationAdded`
(`Software/Libs/Source/Application/Backend.cpp:2616`):

```cpp
if (settings.phone.notifications) {
    sendEventToGui(B2GEvent::PhoneNotificationAdd {notification, isNew});
}
```

`settings.phone.notifications` is a single boolean (`WatchSettings`, version 2). It is also pushed
to the BLE service (`Backend.cpp:251`, `enablePhoneNotification`). Apps cannot filter: the SDK
exposes only `enablePhoneNotification(bool)` while an app runs, and no notification content.

iOS does not filter server-side. ANCS delivers everything the accessory subscribed to; the
per-accessory "Show System Notifications" switch in iOS Settings is the only phone-side control,
and it is all-or-nothing. So per-app control has to be built here.

## The rule model

Bounded, fixed-size, no allocation — it is stored in flash and parsed from a settings blob.

```
NotificationRules
  version            uint8   = 1
  defaultPolicy      enum    { Allow, Block }        // unknown apps; default Block? see below
  quietEnabled       bool
  quietStartMin      uint16  // minutes since midnight, local
  quietEndMin        uint16  // window may cross midnight
  quietDays          uint8   // bit 0 = Monday ... bit 6 = Sunday
  appCount           uint8   // 0..kMaxApps (32)
  apps[32]
     appId[32]       char    // bundle id, NUL-padded, truncated at 31 + NUL
     policy          enum    { Allow, Block }
     flags           uint8   // bit 0: seen with a display name, bit 1: user-touched
```

Decisions and their reasons:

- **Default allow.** A new app that the wearer has never seen is shown, as today. A denied-by-
  default watch is a watch that silently stops working; the feature's job is to subtract, not to
  require setup before the first notification.
- **The list grows on its own.** Every notification whose `appId` is not yet in the table appends
  it with `policy = Allow` and the current default. That is what "identifiers that grows on its
  own" means in storage terms: observation, not configuration, populates it.
- **Eviction.** At 32 apps, the least valuable entry is dropped: first one that is `Allow` and
  never user-touched, oldest by an observation counter; if none, refuse the new entry (it is then
  governed by `defaultPolicy`) rather than forget a decision the wearer made. Refusing is visible
  in the UI ("list full — remove one").
- **Quiet hours block display, not receipt.** During the window the notification is dropped at the
  same gate, before the GUI sees it; nothing is queued for later. If the wearer opens the
  notification list, they see what was allowed. Deferred display is a separate feature and would
  need storage the watch does not have.
- **Category rules are out of scope** for this design; `category` is already parsed and can join
  the model later without changing the storage shape (one more policy byte per app).

## Where it is enforced

One function, one gate, both paths:

```
bool allow(const PhoneNotification& n, uint32_t nowMin, uint8_t weekday);
```

- call site 1: `Backend::onNotificationAdded` — drop before `sendEventToGui`
- call site 2: the removal path — a removal for an id never added must be a no-op (it already is
  keyed on the stored list; verify with a test rather than by reading)
- call site 3: `enablePhoneNotification` — the global switch keeps its meaning (subscription
  level); the new rules are per-notification and do not fight it

Dropped notifications are counted (`droppedSinceBoot`) and logged at `LOG_DEBUG` with the appId;
never with title or message.

## Storage and migration

**The rules do not live in `settings.json`.** That file belongs to the phone: the app writes it
over the file transfer service and the watch only reloads it (`Backend.cpp:2543-2555`). Any save
from a phone that does not know a key drops it, so a rule table stored in `WatchSettings` would
be wiped by the next routine settings write — silently, and exactly when the wearer is away from
their phone being annoyed by notifications. `Settings::Manager::parse` also starts from defaults,
not from the current values, which makes the loss complete rather than partial.

So: `WatchSettings` keeps `phone.notifications` unchanged, and gains only a `bool` for quiet
hours opt-in if the phone is to be allowed to toggle that much. The table and the quiet window
live in their own file in the data partition (`notification-rules.json` / `.bin`), written only
by the watch. The phone may later read and write it through its own file-transfer path, which is
an additive change on the phone side and none on this one.

Parsing is total and defensive: an absent or corrupt file yields the default table (everything
allowed, quiet off) and one log line — the watch must never fail to show notifications because a
policy file is bad.

## UI

Entry: Settings → Notifications, leading to three screens:

1. **Notifications** — master switch (existing boolean), `Quiet hours` row, `Apps` row showing
   "N apps, M blocked".
2. **Quiet hours** — enabled toggle, start, end, days (All / Weekdays / Custom). Time editing uses
   the existing time-picker pattern from the alarm screens.
3. **Apps** — alphabetical list by display name, each row `name` + `Allowed|Blocked`; SELECT
   toggles, LONG/SELECT opens a confirm row for the action. Unknown names fall back to the bundle
   id. The list is bounded to what fits: one row per app, paged like the existing settings lists.

Discovery of display names: ANCS `GetAppAttributes` gives `AppDisplayName` for an app id; cache
it in the rules entry (name not persisted — flash cost; resolved on demand, with the bundle id as
the immediate fallback). The kernel already logs `App ID:` per notification, so the data path is
observable before any UI exists.

## Tests

Host tests (`Tests/Host/kernel`, CMake target as for `ParserANCS_test`):

- allow/block by app id, including an id that differs after the 31st byte (must compare exactly)
- default policy for an unknown app
- quiet window that crosses midnight; day mask; boundaries at start and end minute
- eviction order: untouched Allow entries first, user decisions never evicted; full-table refusal
- rules-file round-trip; a corrupt file yields the default table and does not throw
- the phone-owned case: after a phone-written `settings.json` is loaded, the rules file is
  untouched
- Backend gate: fed a fake clock and a PhoneNotification, `allow()` matches the rule table
- removal of a blocked id is a no-op and does not disturb the list

## Risks

- **TouchGFX screen work is the bulk of the cost.** Screens are generated from `UnaWatchGUI.touchgfx`;
  adding three screens by hand means matching the generated-code conventions (or editing the
  Designer file if it is available). The settings screen family (`settings_screen`,
  `settingsbacklight_screen`, …) is the pattern to copy.
- **Flash writes.** Every toggle rewrites the settings blob. Batch edits per screen exit, and do
  not persist "observed app" appends immediately — persist them on the next settings save.
- **Bundle ids are personal data.** They stay on the watch; they are not sent anywhere, and the log
  must not carry them at INFO.

## Out of scope

Replies and actions, deferred delivery, per-category rules, and the AccessoryNotifications
framework (needs the iOS app and is EU-only).

Also out, by decision: session-scoped muting on behalf of an app ("quiet while a workout runs").
It would need an app-facing capability the SDK declares but does not implement, and a fork-only
API is unusable by apps shipped for stock firmware. If it is ever wanted, it is its own line of
work with its own case, not a rider on this one.
