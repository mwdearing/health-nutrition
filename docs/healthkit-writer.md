# HealthKit writer: planning, delivery and lifecycle

Two halves, in two layers. The **plan** (`HealthKitWritePlanner`) is pure data: which samples a
revision would write. The **delivery worker** (`HealthKitDeliveryWorker`) walks the journal's queue,
asks the app target to carry the plan out, and records what happened. Neither half imports HealthKit;
only the app target's `HealthKitSampleWriter` does.

## What it is
The pure half of the HealthKit writer (NC-07). `HealthKitWritePlanner` in
`ios/NutritionCore/Sources/NutritionJournal/HealthKitWritePlan.swift` answers one question: given a
journal revision and its nutrient totals, which HealthKit samples would be written, and with which
sync metadata? It answers it as plain data. `NutritionJournal` may not import HealthKit —
`scripts/lint_swift_sources.py` forbids `import HealthKit` in that layer, and the rule exists so the
journal stays testable on macOS — so the quantity type is named by its identifier **string**
(`"HKQuantityTypeIdentifierDietaryWater"`) and the app target looks the type up and builds the
`HKQuantitySample` later. Nothing in this module authorizes, saves, queries or deletes anything.

The behavior follows [ADR 0002](adr/0002-healthkit-sync.md), which records what HealthKit actually
did on a device rather than what its documentation says. The three consequences that shape this
plan:

- **One sync identifier per (intake, nutrient)**, `"intake:<intakeID>:<nutrientKey>"` — for example
  `intake:e6677963-418c-4027-b563-551d8a531eed:water`. A shared identifier
  would let two nutrients of one intake resolve against each other; the spike in ADR 0002 gave water
  and protein separate identifiers for exactly this reason. The `intake:<id>:<key>` shape is not a
  free choice here: it is the convention the HealthRelay intake-context v1 receiver contract and its
  golden vectors write, so it matches that contract's worked example and the writer and the receiver
  end up naming the same sample.
- **The sync version is the journal revision.** A higher version replaces the sample; an equal
  version replaces it again (harmless, because the sample is rebuilt entirely from the stored
  revision); a lower version is silently ignored and still reports success, so the writer never
  treats a successful save as proof that the store now holds this revision.
- **Timestamps come from the revision.** `start` and `end` are both `occurredAt`, and the worker
  reads it off the **revision being delivered**, falling back to the entry's own for a row written
  before revisions carried a time. Not the entry's current value: correcting an entry's time moves the
  entry's row and writes a new revision, so an older revision still queued would otherwise be stamped
  with the corrected instant under its own sync version — silently rewriting what that revision said.
  Nothing here reads `Date()` either way: a retry has to rebuild identical metadata, or an
  equal-version replacement would write a different sample than the one it replaces.

## The mapping table
`HealthKitWritePlanner.mappings` is the whole table. The units are the ones HealthKit accepts for
these types, and every total is converted into them with `MeasureUnit` before a spec is built, so
the planner never does arithmetic of its own: `Decimal` throughout, exact powers of ten only.

Every identifier is one of HealthKit's dietary quantity types, **prefix included**: HealthKit spells
the minerals and the vitamins with the same `Dietary` prefix as the macronutrients
(`HKQuantityTypeIdentifierDietarySodium`, `HKQuantityTypeIdentifierDietaryIron`,
`HKQuantityTypeIdentifierDietaryVitaminD`), so an identifier without it would not resolve to a type
and the app target could neither authorize nor build a sample for it. A test asserts that every
identifier in the table starts with `HKQuantityTypeIdentifierDietary`.

| Nutrient key | Also stored as | HealthKit identifier | HealthKit unit |
|---|---|---|---|
| `water` | | `HKQuantityTypeIdentifierDietaryWater` | `mL` |
| `energy` | `energyKcal` | `HKQuantityTypeIdentifierDietaryEnergyConsumed` | `kcal` |
| `protein` | | `HKQuantityTypeIdentifierDietaryProtein` | `g` |
| `carbohydrate` | `carbohydrates` | `HKQuantityTypeIdentifierDietaryCarbohydrates` | `g` |
| `fat` | | `HKQuantityTypeIdentifierDietaryFatTotal` | `g` |
| `fiber` | | `HKQuantityTypeIdentifierDietaryFiber` | `g` |
| `sugar` | `sugars` | `HKQuantityTypeIdentifierDietarySugar` | `g` |
| `sodium` | | `HKQuantityTypeIdentifierDietarySodium` | `mg` |
| `potassium` | | `HKQuantityTypeIdentifierDietaryPotassium` | `mg` |
| `calcium` | | `HKQuantityTypeIdentifierDietaryCalcium` | `mg` |
| `magnesium` | | `HKQuantityTypeIdentifierDietaryMagnesium` | `mg` |
| `iron` | | `HKQuantityTypeIdentifierDietaryIron` | `mg` |
| `zinc` | | `HKQuantityTypeIdentifierDietaryZinc` | `mg` |
| `caffeine` | | `HKQuantityTypeIdentifierDietaryCaffeine` | `mg` |
| `vitaminD` | | `HKQuantityTypeIdentifierDietaryVitaminD` | `mcg` |
| `vitaminB12` | | `HKQuantityTypeIdentifierDietaryVitaminB12` | `mcg` |
| `folate` | | `HKQuantityTypeIdentifierDietaryFolate` | `mcg` |

### The keys the journal really stores
The leftmost key is the **canonical** one: it names the row in `plan`'s output order and it is what
goes into the sync identifier, so a nutrient keeps the same HealthKit sample however the journal
spelled it. The "also stored as" column holds the **aliases**.

The journal does not store one vocabulary. A barcode-backed entry keeps the keys its source uses
verbatim — `LookedUpProduct.standardKeys` and `AddIntakeViewModel.productSnapshot()` write
`energyKcal`, `carbohydrates` and `sugars`, alongside `protein`, `fat`, `fiber`, `sodium`,
`saturatedFat` and `salt` — while hand-entered and recipe totals use the singular canonical names.
Reading only the canonical names meant an entry's energy, carbohydrate and sugar values were treated
as unmapped and never reached HealthKit, so each row also accepts its aliases.

A row resolves its keys in order and takes the first one that is `.known` and converts exactly into
the row's unit:

- a canonical key and its alias both present produce **one** sample, under the canonical key, with
  the canonical value. Two samples for one nutrient would both write to the same HealthKit type and
  the same sync identifier, and which one survives would depend on save order.
- an alias stands in when the canonical key is `.unknown`, `.notApplicable` or
  `.belowReportingThreshold`, which is what a snapshot that recorded only `energyKcal` looks like.

`saturatedFat` and `salt` have no row: HealthKit has no plain "total sugars"-style counterpart that
this table promises, and saturated fat is not part of what the journal totals today, so both are
skipped as unmapped. A key no row maps keeps its own identity in a deletion, so it is never silently
folded into another nutrient.

Conversion is exact: 1500 mg of protein plans as 1.5 g, 1500 mcg of sodium as 1.5 mg, 1 mg of
vitamin D as 1000 mcg, 0.25 L of water as 250 mL. Kilojoules are not a `MeasureUnit` in this
project, so an energy total has to reach the planner already in `kcal`; the planner has no
kilojoule factor to apply and would skip a total it cannot convert.

## What the plan does not write
A total that is `.unknown`, `.notApplicable` or `.belowReportingThreshold` is skipped, and so is:

- a nutrient key with no mapping in the table,
- an international-unit total for any nutrient but vitamin D (HealthKit has no IU dietary unit, and an
  IU of vitamin A or E is a different amount depending on the form, which the label figure does not say).
  An IU of vitamin D is defined as 0.025 mcg, so a vitamin D total in IU is written in mcg: 400 IU is
  10 mcg. The factor lives on the vitamin D row of the mapping table (`amountPerInternationalUnit`), and
  the daily totals use the same restatement. Entries already delivered before this change are not
  re-delivered, so a past day whose vitamin D was stated only in IU keeps no Health sample for it,
- a total whose unit cannot be converted to the mapped unit, such as energy in grams.

Skipping means *no sample at all*, never a sample of zero: the journal reads an absent nutrient as
unknown, and writing 0 would turn "not stated" into "none" in the Health app. A nutrient that is
genuinely `.known(0)` is a label statement and is written as zero.

Water is not special-cased: the `water` total is the milliliters of the intake's volume component,
which the caller passes in like any other total.

## Determinism
`plan(intakeID:revision:occurredAt:totals:)` returns the specs sorted by nutrient key, so the same
totals always plan the same order no matter how the totals dictionary was built.

## Deletion
`deletion(intakeID:keys:)` returns the sync identifiers to remove, sorted and deduplicated. Per ADR
0002 the journal keys nothing off a HealthKit UUID — UUIDs change on every accepted save — and a
delete goes by sync identifier **and** this app's own source, so a sample another app wrote is never
touched. `HealthKitSampleSpec` deliberately carries no UUID field for the same reason.

**A delete covers every key the caller passes, not only the ones this revision writes.** A later
revision can drop a nutrient: the plan then produces no sample for it (an unknown total is skipped,
never written as zero), so nothing would replace the sample an earlier revision wrote and Health would
keep showing a stale value. Deleting the stale sample and then writing the current revision is the
only way to retract it, which is why the identifiers are a superset of the ones `plan` returns for the
same keys. Which keys a delete covers is the caller's decision — the journal knows what a revision
recorded — so the planner lists every key it is given. An alias is resolved to its canonical key
first, so a caller that names a nutrient the way a snapshot stored it still deletes the sample that
was written.

## The delivery worker

`HealthKitDeliveryWorker` in
`ios/NutritionCore/Sources/NutritionJournal/HealthKitDeliveryWorker.swift` is the other half. One
`runOnce(now:)` walks `pendingOutbox()` in the store's own order — oldest revision first, upsert
before delete within a revision — and handles only the operations addressed to `.healthKit`.
**Operations for any other destination are left untouched**: a relay operation is not this worker's
to deliver, and acknowledging one would record another destination's delivery as done.

`now` is a parameter rather than a read of `Date()`, because it decides two things that must be
predictable: whether an operation is due, and when a retry is scheduled.

### What an upsert does

1. **Totals.** The totals for `(intakeID, revision)` come from an injected `NutrientTotalsProvider`,
   which **throws** when it cannot read the revision. This matters: the worker treats empty totals as
   "this revision states no nutrient", which would delete everything the earlier revisions wrote as
   stale, save nothing and acknowledge the operation. A failed read must never become a successful
   empty revision, so the failure has to reach the worker and leave the operation pending.

   `JournalSnapshotTotals` is the default. A product snapshot's nutrients are stated on `labelBasis`
   (typically per 100 g), **not** for the amount the component records: a 40 g portion of a product
   whose label states 13 g of protein per 100 g carries 5.2 g. So the stated value is **scaled** by
   that basis and the logged quantity, with the `Decimal` arithmetic
   `IntakeContextSnapshotBasis.scalingFactor(labelBasis:logged:)` already uses for the relay encoder
   (a "per 100 g or mL" label on logged amounts that are all weights or all volumes (summed) falls back to per 100 g or per 100 mL, and the relay encoder takes the same fallback since #395)
   (no float; see `contracts/nutrients/decimal-rules.md`, "The journal keeps the digits its arithmetic
   gives"), and the stated unit is kept for the planner to convert. **Nothing is written
   for the snapshot when that basis cannot be resolved** ("per 100 kcal", or "per 100 g or mL" on a count, a mix of weight and volume, or a negative amount) or the
   logged components cannot answer it: an unscaled label value states the whole package rather than
   the portion eaten, so the planner plans no sample rather than a wrong one. A nutrient the label
   states as `.unknown`, `.notApplicable` or below the reporting threshold is likewise omitted, and a
   snapshot's own `water` never replaces the volume the components record. Water is otherwise the one
   value that comes from the components: a **water-category** intake's volume components, because
   volume is dietary water when the entry is a drink. 250 mL of milk, juice or oil is not, and is not
   counted. A key the mapping table has no row for is passed through untouched; the planner decides
   which keys are writeable.
2. **Plan.** `HealthKitWritePlanner.plan(intakeID:revision:occurredAt:totals:)` turns them into
   `[HealthKitSampleSpec]`, ordered by nutrient key, stamped with the revision's own `occurredAt`.
3. **Stale deletion.** For any revision after the first, the samples for mapped nutrients **this plan
   does not write** are deleted first, then the plan is saved. The order matters: an edit can drop a
   nutrient, an unknown total plans no sample, so nothing would replace what an earlier revision left
   and Health would keep showing it. Revision 1 deletes nothing — nothing has been written yet.
4. **Save**, then **acknowledge**. The acknowledgement stamps `acknowledgedAt` and moves the
   projection to `succeeded`, so `pendingOutbox()` stops offering the operation.

### Revisions are delivered in order, per intake

**A later operation for an intake waits behind an unresolved earlier one.** Revisions are delivered
oldest first, and an operation that is not due, that failed, or that is waiting for a person holds up
everything after it for the same intake; those later operations report `.blocked`.

Writing them out of order is not a cosmetic problem. If revision 2 is saved while revision 1 is still
waiting, and revision 2 dropped a nutrient, then no higher-version sample protects that nutrient. When
revision 1 is finally delivered, HealthKit accepts its obsolete sample — ADR 0002's run showed a lower
version is **silently ignored but still accepted as a save** — and stale nutrition data reappears.

**A failed acknowledgement is unresolved too.** If the samples reach HealthKit but the store cannot
record the delivery, the operation is still queued, so the outcome is `.notAcknowledged` rather than
delivered. Letting the run continue to a newer revision would set up exactly the same failure on the
next run, which would redeliver the older revision into a queue where its stale-sample deletion has
already removed the protection.

### Retraction is per type

A delete classifies every mapped type as exactly one of three things, without reading the journal at
all: **authorized**, so its samples are deleted; **explicitly denied**, so it cannot be deleted and is
named in a partial retraction; or **never asked** (`.notDetermined`), so nothing can exist for it and
it is silently skipped rather than counted as denied. So the retraction deletes what it may and reports
`.partlyRetracted`, naming the denied type identifiers — only those keep the operation queued and the
projection at `needsAttention`.

### A projection update matches the operation's action

Deleting an intake does **not** bump its revision, so a queued upsert and a queued delete for that
intake share an intake id, a revision number and a destination, and differ only by action. The store
therefore matches the projection on **intake, revision, destination and action**: without the action,
acknowledging the stale upsert marks the delete `succeeded`, and the app reports a finished retraction
while the samples are still in Health.

### What a delete does

Every mapped key for the intake is deleted, whether or not the current revision ever wrote it, because
an earlier revision may have. The operation is acknowledged when the deletion returns. A delivered
delete also marks any still-queued upsert for that intake **superseded**: its samples were just
retracted, so writing it would put back exactly what was removed.

### Authorization

Write access is asked per quantity type (`canWrite(identifiers:)`) before anything is written, not
after a save fails. ADR 0002's run showed the permission sheet under-reports what it granted, so
`HKHealthStore.authorizationStatus(for:)` is the answer the writer trusts. A type that is not
authorized produces the same typed `HealthSampleWriterError.authorizationDenied` a failed save would,
so both routes end in the same place.

## Retry policy

| Failure | What happens |
|---|---|
| `authorizationDenied` | Projection becomes `needsAttention`, the operation is **suspended**, no retry is scheduled. |
| `HealthSampleRejectedError` (a rejected **save**) | Same: the operation is **suspended** with the reason stored alongside it. |
| `HealthSampleWriterError.transient` | `attempts` grows by one, `nextAttemptAt` moves out along the backoff. |
| Any other error, including a failed totals read | Treated as transient: retrying is the safe direction. |
| The store's acknowledgement throws after a successful write | Reported as `.notAcknowledged`, which is **unresolved**. |

A denial is never retried because **retrying cannot grant Health access**. A worker that retried it
would fail on a timer forever and hide the real problem behind a queue that never drains; leaving the
projection in `needsAttention` puts it in front of a person instead.

### A rejected save is permanent, and only a rejected save

`HKError.errorInvalidArgument` on a **save** is the other failure waiting cannot fix, and it used to
fall through to the transient branch, so it backed off on the 1/5/30-minute-then-2-hours schedule
**forever**. Apple's
[save contract](https://developer.apple.com/documentation/healthkit/hkhealthstore/save%28_%3Awithcompletion%3A%29-47iwb)
counts an invalid argument as a save failure, and the app target cannot argue with it: a retry rebuilds
the same `HKQuantitySample` from the same immutable journal revision, down to the sync version, so the
identical sample is rejected identically every time. `classifySaveFailure(_:)` therefore raises
`HealthSampleRejectedError` for that code alone, and the worker marks the operation `needsAttention`
rather than scheduling a retry that cannot succeed — the entry, or the plan built from it, has to
change first, and that is a person's decision.

**Only the save path.** Apple defines `errorInvalidArgument` as the app passing an invalid argument to a
HealthKit API, not as a rejected sample, so the same code from `ownSamples(type:syncIdentifier:)` or
`healthStore.delete(_:)` stays **transient** on the ordinary `classify(_:)` path. There is no immutable
sample behind those calls for a person to correct, an app update may well fix the call that made them,
and the operation is still queued rather than parked. A unit symbol the writer does not recognize is
transient for the same reason: it means the writer's table and the planner's disagree, which a later
build may fix.

### The three failure classes, and which is which

`HealthSampleWriterError` remains the pair a conformer can always answer — refused authorization, or
worth another attempt — and `HealthSampleRejectedError` is the third class, deliberately a separate type
so the `catch` that parks an operation reads as the decision it is. **A conformer must raise
`HealthSampleRejectedError` for a rejected save rather than folding it into `.transient`**; a different
implementation following the two-case wording alone would resume the endless backoff this exists to
prevent. The three, and what each needs:

| Class | Raised when | Needs |
|---|---|---|
| `authorizationDenied` | Write access to a type is refused, or a save reports it. | A person to grant access. |
| `HealthSampleRejectedError` | A **save** reports `errorInvalidArgument`. | The plan or the entry to change. |
| `.transient` | Everything else, including an invalid argument on a query or deletion. | Another attempt, or a later build. |

### The reason is stored, not recomputed

A denial and a rejected sample are parked in the **same** state, and only the reason tells them apart —
so the reason is persisted on the outbox operation (`suspensionReason`) and read back on every later run
and after every relaunch. Recomputing it from the state gave every suspended operation the same
"waiting to be re-armed after a denial" phrasing, which presented a rejected sample as an
authorization problem and discarded the diagnostic needed to resolve it: the entry looked like it needed
Health permission rather than a corrected plan. `JournalDeliverySuspension` is the refinement that carries
it, and a store that cannot persist a reason still satisfies `JournalOutboxDelivery`.

Suspension has to be **explicit state**, not the absence of a retry date. A denied operation records
`nextAttemptAt == nil`, which reads identically to "due now" — the very first attempt also has no date
— so a run that inferred it from the operation would retry the denied write on every pass and grow its
attempt count forever. The worker therefore asks the store which operations are suspended
(`suspendedOperationIDs()`) and leaves those alone. **Re-arming is a deliberate act**:
`rearmDelivery(operationID:)` clears the suspension and makes the operation due again, and only a person
decides when a denial has actually been resolved.

**A suspension belongs to the operation, not to a projection.** An edit supersedes the earlier
projections while leaving their operations pending, so a denied revision 1 whose projection has just
gone noncurrent is still an undelivered, suspended operation. `suspendedOperationIDs()` therefore reads
the stored reason off the outbox rows themselves rather than matching `needsAttention` projections;
filtering on `isCurrent` would drop the suspension, retry the denied write forever and block the newer
revision indefinitely.

Both halves of a suspension have to reach the operation, superseded or not, and that includes the
moment the suspension is **recorded**. An edit queued *before* the revision's first delivery attempt has
already superseded its projection, so a denial arriving afterwards found only current projections to
mark: nothing became `needsAttention`, the operation looked due, and every automatic run retried it and
grew its attempt count. `recordFailure` therefore writes `needsAttention` to the operation's own
projection whatever its currency, and `rearmDelivery` clears it from the same place. Every other
projection update — an acknowledgement, a transient failure — deliberately touches current projections
only.

### A suspension is also shown on the current projection

A state nobody can see is not something a person can act on. `EntryDetailViewModel` reads only current
projections, so a suspension recorded on a superseded projection left the entry screen showing a plain
**pending** destination while its queue was parked and every later operation blocked behind it.
`recordFailure` therefore also marks the current projection for that destination `needsAttention`.

That propagation is **display only**, and deliberately does not feed back into suspension:
`suspendedOperationIDs()` reads the stored reasons off the outbox rows, so the newer operation — whose
revision the current projection now names, and which has never been attempted — is not parked by an
older operation's state. Suspension follows an attempt; nothing else does.

Re-arming clears the propagated state too, and only when the intake has no other suspended operation,
so the entry stops showing a condition that no longer exists while a second parked operation behind it
keeps its own visible.

### A correction supersedes a suspension; re-arming retries it

Parking an operation and then blocking everything behind it made both of a person's remedies useless.
An **edit** queued a newer revision that nothing would ever deliver, and a **deletion** queued a
retraction that never ran, leaving the samples the entry had written stranded in Health — while
re-arming merely rebuilt and retried the same rejected revision, which fails identically because the
plan comes from the same immutable journal revision.

So a suspended operation is **superseded** rather than retried when the queue already holds the work
that replaces it: a newer revision, or a retraction of the same intake. A retraction counts at the same
revision, because deleting an intake does not bump it. The suspended operation is acknowledged as
`.superseded` — skipped, never offered to the writer — and the newer one is delivered in the same run.

**Re-arming keeps its own, narrower job:** clearing the suspension so the *same* revision is attempted
again. That is the repair for a denial a person has since resolved in Health, and it is deliberately not
a way to retry a rejected sample, which needs the entry changed instead.

The backoff is **1, 5 and 30 minutes, then every 2 hours**
(`HealthKitDeliveryWorker.backoffSeconds(afterAttempt:)`). Backoff rather than a fixed interval: one
failure is usually a store error, while a failure that never clears is a device that is asleep or out of
battery, where an hourly retry costs nothing. The schedule is indexed by the failure **being handled**
— the count including the one in progress, which `recordFailure` has not written yet — so the first
failure waits a minute, the second five, and the wait never shrinks.

A failed delivery **stays in the queue**. Only a recorded success is removed from it, because a
delivery that was not recorded must not be forgotten. An operation whose `nextAttemptAt` is still in
the future is skipped and reported as `.notDue`.

A retry rebuilds the plan from the stored revision, so it is byte-identical to the first attempt: an
equal-version replacement, which ADR 0002's run showed HealthKit accepts and which changes nothing.

## Delivery is on in every build, and starts when the person connects

`AppServices` opens `SwiftDataJournalStore` with `.healthKit` enabled in every build, so every logged
revision queues a HealthKit operation. Queuing is not writing: `HealthKitDeliveryStatus`
(`ios/HealthNutrition/Sources/HealthKitDeliveryStatus.swift`) starts no automatic run before Health has
been asked about every mapped type, and Health is asked only when the person taps **Connect Apple
Health** in Settings. An entry logged before connecting therefore waits on the device and is written
when they connect; nothing reaches Health for someone who never does. Snapshot nutrients are scaled by
the logged amount before they are written (see the planner section above).

The Settings row reads write access per mapped type from `HKHealthStore.authorizationStatus(for:)`,
which, unlike read access, HealthKit reports truthfully, and shows Not connected, Connected, Partly
allowed, Turned off in Health, or Needs your answer (a build that maps more types than the person was
asked about). Its button asks again where Health still can; where every type was already answered, the
same call re-arms what a denial parked and runs a pass, because iOS shows the sheet only once and the
answer is changed in the Health app.

What each entry currently has in Health is kept in a ledger (`HealthKitWrittenRecord`, journal
schema V8): every delivery records the nutrient keys it wrote plus any refused keys that may still
hold a sample, and a retraction records what it could not remove. An edit or delete decides which
denied types strand a sample from that ledger, not from projection states, which are not updated for
a revision a later edit or delete superseded. An entry with no ledger row (delivered by an earlier
build, or restored) falls back to every earlier revision's plan, which only errs toward asking.

With mixed permissions an upsert writes the nutrients Health allows and parks the operation in
`needsAttention` with the refused nutrients named, so one turned-off type never keeps the rest of an
entry out of Health. Stale-sample deletion on an edit only touches types this app may write; an edit that drops a nutrient whose sample can still be in Health (stated by the newest fully delivered revision or a later attempted one) and whose type is no longer writable parks too, because the old sample cannot be removed. Allowing
the refused types later re-delivers the same revision, an equal-version replacement of what was
already written.

A change of access made in the Health app re-arms parked operations on the next automatic run: the
first run of a launch when access differs from what the previous launch recorded (kept in user defaults), and any run that sees different access from the one before (counts or the set of allowed types),
re-arms every suspended operation before it reads the queue. An operation that is still refused simply
parks again with the same reason.

Entries logged by an earlier build that queued nothing for HealthKit keep their `disabled` projection
and are not written retroactively.

The debug tab (`HealthKitDeliveryDebugSection`, at the bottom of the same file, behind `#if DEBUG`)
shows the same state in full: the pending, needing-attention and suspended counts plus the last run's
outcome list, with buttons to request access, run a pass and re-arm. Today carries one line of the same
counts in a debug build.

### The automatic-run gate

An automatic run — one the app starts itself after a journal change or on foreground — waits until
**every** mapped type that resolves has been asked about; a partial request does not open the gate,
because the types it left out stay `.notDetermined`, which the writer reads as denied and the worker
then parks for good. Both requests ask for the whole `mappings` table, not
only the two types the spike writes, and the spike's transcript lists exactly which identifiers were
requested. Answering that sheet also re-arms every suspended operation and runs one delivery pass
immediately, so an operation parked for a missing request is retried in the same action rather than
at the next launch.

The relay destination is queued only once the person has connected a receiver, and no screen offers that yet.

## Tests
`ios/NutritionCore/Tests/NutritionJournalTests/HealthKitWritePlanTests.swift` covers the identifier
and version shape, the dietary prefix on every identifier, the journal's stored vocabulary and its
aliases, every skip case, the exact conversions, water, the deterministic order, the timestamps and
the deletion identifiers.

`ios/NutritionCore/Tests/NutritionJournalTests/HealthKitDeliveryWorkerTests.swift` covers the worker
against a real on-disk store and a fake writer: an upsert writes the plan and acknowledges, an edit
deletes the stale nutrient before saving, a delete removes every mapped identifier, a denied type goes
to `needsAttention` without a retry, a transient failure is rescheduled on the backoff and grows
across attempts, an operation that is not due is skipped, another destination's operations are left
alone, an acknowledged operation is not delivered again, and a retry rebuilds the same specs. It also
covers the cases above that are easy to get wrong: a newer revision is **blocked** behind an unresolved
earlier one (not due, and failed-and-retrying), a failed totals read leaves the operation pending
instead of writing an empty revision, snapshot nutrients are scaled by the logged amount (per 100 g,
per serving, and never an unscaled value; an unresolvable basis writes nothing), a suspended
operation is skipped by later runs and returns after being re-armed, repeated failures follow
1/5/30 minutes, a retraction removes the authorized types while naming the denied ones, volume only
counts as water for a water-category intake, and acknowledging a stale upsert does not mark the delete
projection `succeeded`. It also covers the retry edge cases: a denial recorded on a projection an earlier edit had
already superseded still suspends the operation and is shown on the current projection, a sample
HealthKit rejects goes to `needsAttention` instead of being retried, the stored reason is reported again
on every later run for both a rejection and a denial, and a correction or a retraction supersedes a
suspended operation while re-arming still retries the revision it names. `swift test` runs on macOS in
CI; the values are synthetic.