# Erase all data

Status: Current. Reviewed whenever a store is added or a connection starts writing anywhere.

**Settings > Your data** offers **Erase all data** after a confirmation that says what is removed and that the action cannot be undone. Erase runs each local store eraser, resets the app's display preferences and reminder, removes export files the app can still reach, and clears the community session from this device's Keychain. It does not contact the community server: the server account, shared submissions and any independently approved catalog snapshot remain. It does not remove copies already shared to another app or service.

Code: `ios/NutritionCore/Sources/NutritionJournal/JournalErase.swift` holds the
`JournalErasing` protocol; `ConnectionsPrivacyViewModel.eraseAllData()` runs the
injected local stores and cleanup operations. Erase does not call server sign-out,
account deletion or label retraction.

## What is erased

The five SwiftData stores live under Application Support. Each store deletes its rows, then removes its store file and the `-wal` and `-shm` files beside it, then reopens an empty store at the same place. The journal store did this first (#761); the favorites, recipes and goals stores do the same since #228 item 1. A failed checkpoint, removal or reopen is reported as a failed erase, never as a clean one, and a failed reopen is retried by the store's next call.

| File | Store | Rows removed |
| --- | --- | --- |
| `journal.store` | `SwiftDataJournalStore` | Intake entries, revision history, product snapshots, projections and queued outbox operations, including deletion tombstones. |
| `favorites.store` | `SwiftDataFavoritesStore` | Favorite templates. |
| `recipes.store` | `SwiftDataRecipeStore` | Recipe versions and recipe tombstones. |
| `goals.store` | `SwiftDataGoalStore` | Daily nutrient targets, the weight plan and goal restore receipts. |
| `medications.store` | `SwiftDataMedicationStore` | Medications and their doses. Erased last. |

Each store saves its own row deletion. If a store fails, erase reports a partial failure and still attempts the other local cleanup steps. The screen must not report full success when an eraser fails.

### Display preferences

Erase removes all thirteen keys owned by `UserDefaultsDisplayPreferences` from the app's defaults domain:

| Category | Keys removed |
| --- | --- |
| Units and quick water (2) | `display.unitSystem`, `display.quickWaterMilliliters` |
| First-run state (3) | `display.hasSeenWelcome`, `display.checklistHidden`, `display.hasReviewedUnits` |
| Daily reminder (2) | `display.reminder.on`, `display.reminder.time` |
| Today goals (2) | `display.goals.hiddenOnToday`, `display.goals.waterDefaultSeeded` |
| Sharing disclosure, separately acknowledged per account (1) | `display.community.disclosureSeen` |
| Vitamins and minerals comparison group (1) | `display.reference.group` |
| Medication log switch (1) | `display.medicationLog.on` |
| Macro split the gram goals follow (1) | `display.goals.macroSplit` |

Removing the keys restores defaults; it does not write replacement values, with one exception: `display.goals.waterDefaultSeeded` is set to true again right after the erase, so the default water goal is not written back into the just-erased goal store. The reminder's pending notification is also removed. The custom and medication reminders are separate stores: their settings and pending or delivered notifications are removed by their own erasers (the medication one sweeps by the `medication-reminder-` prefix and is awaited before the check), and the erase check names any still pending, or any removal it could not confirm. The disclosure will be shown again when the relevant account next signs in on this device.

### Other local cleanup

- The relay receiver address and intake token are removed from this device's Keychain, before the journal is erased. A failure is listed as "relay connection". The consent to use them (`relay.consentSince` in the app's defaults domain, with any recorded pause and the installation id) is removed first. A relay run in progress is waited for, like a Health pass; if it does not finish in time, nothing is erased.
- The local Keychain session stored on this device is cleared. A Keychain failure is reported as a partial erase, while other local erasers still run. This is local credential removal only; no server logout or account deletion request is made.
- Export files named `journal-export-….json` in the temporary directory are removed, including files left by an earlier app launch. A file that cannot be deleted is reported as a failed cleanup.
- The supplement list's times and days (`supplementStack.schedules` in the app's defaults domain) and the times each Taken was for (`supplementStack.taken`) are removed by `UserDefaultsSupplementStackStore`. The items themselves are favorites and go with `favorites.store`.
- The screen clears its export state and entry count when erase begins so it does not keep offering data that is being removed.
- Saved meals (the `library.savedMeals.v1` key in the app's defaults domain, and the `library.savedMeals.restoreReceipt.v1` key a restore leaves) are removed by their own eraser. After a successful erase the saved meals list is read again and any Undo offer for a logged meal is dropped. See [Saved meals](saved-meals.md).

## The widgets' summary

The Today widgets read a small summary file in the App Group container (see [Widgets](widgets.md)). Erase all
data first replaces the summary with an empty one and then removes the summary's folder and asks the widgets to
refresh; Today then reloads empty and writes the real empty day, so they show "Nothing logged today". If a
summary an earlier build kept in the container root cannot be removed, the erase reports a failure after the
folder's summary has been emptied.

A paired Apple Watch is handed the same summary (see [Widgets](widgets.md)). Erase all data also replaces what the
phone last sent the Watch with an empty envelope under a new erase generation; if the Watch connection is not yet
active the empty envelope is held and sent on activation, and an erase not yet delivered when the app is closed is
remembered (two numbers, no figures) and sent at the next launch. The system delivers it when the Watch is next reachable,
so a Watch that is off or away during the erase keeps its copy until then, limited to the rest of the same day
because a summary from an earlier day shows dashes.

## What remains

- **The community server account and submissions.** Local erase does not call the server. Use account controls to sign out or delete an account. Account deletion removes that profile and its submissions; an independently approved owner-reviewed catalog snapshot can remain without contributor identity.
- **Export copies outside the app.** A file shared through the system share sheet belongs to Files, mail, cloud storage or another destination. This app no longer has a handle to that copy and cannot remove it.
- **Apple Health.** After the person connects Apple Health in Settings and allows it, nutrients from real logged food and water entries are written to HealthKit; a debug build's HealthKit screen can also write separate test samples. Erasing local rows does not remove HealthKit samples already written. HealthKit has its own store.
- **HealthRelay.** Entries already sent to the person's own receiver stay there. Erase removes the address and token from this device and does not contact the receiver.

On a successful erase, every store's files are removed after its rows are deleted, so the deleted rows are not kept in those files; a partial erase leaves them until Retry. This documentation does not promise a forensic wipe, a particular file-protection class or that old database bytes cannot be recovered from any store. Device-level protection and physical erase behavior have not been established by this change.

## Checking it

`ios/NutritionCore/Tests/NutritionJournalTests/JournalEraseTests.swift` covers each store: the journal comes back empty including pending outbox operations and revisions, favorites and recipes come back empty, a `create()` after an erase succeeds, and a closed store throws its own `.closed` error instead of reporting success.
`ios/NutritionCore/Tests/NutritionUITests/ConnectionsPrivacyEraseTests.swift` covers the screen: every injected store runs, every reachable export file is removed, a file that cannot be deleted is reported as a failed erase, and a local account cleanup failure is reported while the other erasers still run. `AccountViewModelTests.swift` covers delayed restore/sign-in/profile replies after erase. `AppServicesEraseTests.swift` verifies the app supplies its local account cleanup hook without calling server sign-out or account deletion.
`ios/NutritionCore/Tests/ConnectionsPrivacyTests/ConnectionsPrivacyPreferenceTests.swift` covers the display preferences: the owned keys are removed from the defaults domain by the erase, the screen goes back to its defaults, and the in-memory implementation clears the same way.
