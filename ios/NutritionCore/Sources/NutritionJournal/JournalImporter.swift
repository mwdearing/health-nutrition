import CryptoKit
import Foundation
import NutritionDomain

/// Why an import did not complete. Most failures leave both stores unchanged; `partialRestore` means the
/// favorites write and its protected journal undo both failed, so restored journal rows may remain.
public enum JournalImportError: Error, Sendable, Equatable {
    /// The encoded file or its combined collections exceed the import limits for this build.
    case tooLarge
    /// The document declares a schema version this build does not read. Its fields are not guessed at.
    case unsupportedVersion
    /// The store already holds intakes, active or deleted. This version restores into an empty journal
    /// only; it does not merge one journal into another.
    case notEmpty
    /// A version 4 file states the whole saved meals list, and the phone already keeps saved meals. It is not
    /// merged into them.
    case savedMealsNotEmpty
    /// The bytes are not a journal export at all: not JSON, or not the shape the schema describes.
    case malformed(String)
    /// The restore finished and every row is written, but the restore-in-progress flag could not be removed.
    /// The rows stay; the flag is the only thing left behind.
    case cleanupIncomplete
    /// Every part of this file is already written and the restore-in-progress flag was left behind. The retry
    /// clears the flag and writes nothing, so the restore is reported as finished, not as a refusal (#1172).
    case alreadyRestored
    /// The file is a version 1 export that cannot be restored as it stands: a snapshot nothing defines,
    /// a revision history that does not line up, an amount that is not exact decimal text.
    case corrupt(String)
    /// Favorites could not be restored and the journal refused its narrow undo. These counts describe
    /// rows from the restore that may remain; no entry content or underlying store error is exposed.
    /// The counts are what this file's entries still hold in the journal; nil when the journal could not be read, so the
    /// count is unknown rather than zero.
    case partialRestore(retainedIntakes: Int?, retainedTombstones: Int?, retainedRecipes: Int = 0)
    /// A write failed after the journal was written, and the undo put everything back. Nothing from the file remains.
    case rolledBack
}

/// What one import wrote. Counts, not content: the journal itself is the record of what was restored.
public struct JournalImportSummary: Sendable, Equatable {
    /// Active intakes written.
    public var intakes: Int
    /// Revisions written across all of them.
    public var revisions: Int
    /// Deleted intakes written back as tombstones.
    public var tombstones: Int
    /// Favorites written.
    public var favorites: Int
    /// Product snapshots written, so a restored entry needs no catalog lookup.
    public var products: Int
    /// Saved meals written.
    public var savedMeals: Int
    /// Restored entries whose product is kept out of Library > Products.
    public var keptOutOfLibrary: Int
    /// Goals written, for a nutrient that had no goal on the device. A goal already there is not counted.
    public var goals: Int
    /// Medications written, for a medication whose identifier and name the device did not hold. A medication already there is not counted.
    public var medications: Int
    /// Doses written, for a dose whose identifier the device did not hold and whose medication it holds.
    public var medicationDoses: Int
    /// Recipes written, for a recipe the device did not know. A recipe already there, or deleted there, is not counted.
    public var recipes: Int

    public init(intakes: Int, revisions: Int, tombstones: Int, favorites: Int, products: Int, savedMeals: Int = 0,
                keptOutOfLibrary: Int = 0, goals: Int = 0, medications: Int = 0, medicationDoses: Int = 0,
                recipes: Int = 0) {
        self.intakes = intakes
        self.revisions = revisions
        self.tombstones = tombstones
        self.favorites = favorites
        self.products = products
        self.savedMeals = savedMeals
        self.keptOutOfLibrary = keptOutOfLibrary
        self.goals = goals
        self.medications = medications
        self.medicationDoses = medicationDoses
        self.recipes = recipes
    }
}

extension ProductDefinition {
    /// The product snapshot an export describes.
    ///
    /// The document carries the identity of the product, where it came from and what kind of product it
    /// is, but not the nutrient values it states, so a snapshot built from one states none. The kind
    /// comes across as the document states it, and a version 1 document — which has no kind at all —
    /// reads as the food that every product in it was.
    ///
    /// Where the store already knows the snapshot, its values are kept instead; see
    /// `SwiftDataJournalStore.restoreSnapshot`.
    init(provenance: JournalExportProvenance) {
        self.init(
            snapshotID: provenance.snapshotID, productID: provenance.productID, name: provenance.name,
            brand: provenance.brand, barcode: provenance.barcode, labelBasis: provenance.labelBasis,
            catalogOrigin: provenance.catalogOrigin, catalogVersion: provenance.catalogVersion,
            kind: provenance.kind)
    }
}

/// The keys each object in a version 1 export has, taken from `contracts/journal-export/v1.schema.json`.
///
/// Every object the v1 schema defines lists all of its properties in `required` and forbids any other
/// through `additionalProperties: false`, so one set per object is both the required list and the allowed
/// list. A test holds these sets to the committed schema, so they cannot drift from the contract.
///
/// The schema version is checked separately: `readDocument` has already turned a version spelled as text
/// into the number the export writes, and the constant is compared there.
enum JournalImportV1Keys {
    static let root: Set<String> = [
        "schema_version", "exported_at", "app_version", "intakes", "tombstones", "favorites", "products",
    ]
    static let intake: Set<String> = [
        "id", "category", "occurred_at", "time_zone", "meal", "note", "current_revision", "revisions",
    ]
    static let revision: Set<String> = [
        "number", "created_at", "change_reason", "product_snapshot_id", "provenance", "components",
    ]
    static let provenance: Set<String> = [
        "snapshot_id", "product_id", "name", "brand", "barcode", "label_basis", "catalog_origin",
        "catalog_version",
    ]
    static let component: Set<String> = ["component_id", "name", "amount", "unit", "value_state"]
    static let tombstone: Set<String> = ["intake_id", "revision", "occurred_at", "time_zone"]
    static let favorite: Set<String> = [
        "id", "display_name", "category", "meal", "product_snapshot_id", "components",
    ]
}

/// The keys each object in a version 2 export has, taken from `contracts/journal-export/v2.schema.json`.
///
/// Version 2 is version 1 with one field: a product's `kind`. Every other object is unchanged, so the
/// sets are the version 1 sets taken again, and the one that differs is the provenance.
enum JournalImportV2Keys {
    static let root = JournalImportV1Keys.root
    static let intake = JournalImportV1Keys.intake
    static let revision = JournalImportV1Keys.revision
    static let provenance: Set<String> = JournalImportV1Keys.provenance.union(["kind"])
    static let component = JournalImportV1Keys.component
    static let tombstone = JournalImportV1Keys.tombstone
    static let favorite = JournalImportV1Keys.favorite
}

/// The keys each object in a version 3 export has, taken from `contracts/journal-export/v3.schema.json`.
///
/// Version 3 is version 2 with a revision's own `occurred_at` and `time_zone`, both required and nullable.
enum JournalImportV3Keys {
    static let root = JournalImportV2Keys.root
    static let intake = JournalImportV2Keys.intake
    static let revision: Set<String> = JournalImportV2Keys.revision.union(["occurred_at", "time_zone"])
    static let provenance = JournalImportV2Keys.provenance
    static let component = JournalImportV2Keys.component
    static let tombstone = JournalImportV2Keys.tombstone
    static let favorite = JournalImportV2Keys.favorite
}

/// The keys each object in a version 5 export has, taken from `contracts/journal-export/v5.schema.json`.
///
/// Version 5 is version 4 with `kept_out_of_library` at the root: the intake ids whose product is kept out of
/// Library > Products. Every other object is as it was in version 4.
enum JournalImportV5Keys {
    static let root: Set<String> = JournalImportV4Keys.root.union(["kept_out_of_library"])
}

/// The keys each object in a version 6 export has, taken from `contracts/journal-export/v6.schema.json`.
///
/// Version 8 is version 6 with `goals` at the root: one daily goal per nutrient, as a nutrient key, a target and a unit.
enum JournalImportV8Keys {
    static let root: Set<String> = JournalImportV6Keys.root.union(["goals"])
    static let goal: Set<String> = ["nutrient", "target", "unit"]
}

/// The keys each object in a version 9 export has, taken from `contracts/journal-export/v9.schema.json`.
///
/// Version 9 is version 8 with `medications` and `medication_doses` at the root, each a medication or a dose as the schema
/// states them. Every other object is as it was in version 8.
enum JournalImportV9Keys {
    static let root: Set<String> = JournalImportV8Keys.root.union(["medications", "medication_doses"])
    static let medication: Set<String> = ["id", "name", "unit", "schedule_days", "is_archived"]
    static let medicationDose: Set<String> = [
        "id", "medication_id", "taken_at", "time_zone", "amount", "unit", "site", "note",
    ]
}

/// The keys each object in a version 11 export has, taken from `contracts/journal-export/v11.schema.json`.
///
/// Version 11 is version 10 with `recipes` at the root: each recipe with every version of it.
enum JournalImportV11Keys {
    static let root: Set<String> = JournalImportV9Keys.root.union(["recipes"])
    static let recipe: Set<String> = ["recipe_id", "versions"]
    static let version: Set<String> = ["number", "title", "notes", "created_at", "yield", "ingredients"]
    static let yield: Set<String> = ["kind", "amount", "unit"]
    static let ingredient: Set<String> = [
        "ingredient_id", "name", "amount", "unit", "basis_unit", "density", "source_note", "nutrients",
    ]
    static let nutrient: Set<String> = ["nutrient", "state", "amount", "unit"]
}

/// Version 6 is version 5 with `logged_units` at the root: the unit each spoon, cup or fluid-ounce component was
/// logged in. Every other object is as it was in version 5.
enum JournalImportV6Keys {
    static let root: Set<String> = JournalImportV5Keys.root.union(["logged_units"])
    static let loggedUnit: Set<String> = ["intake_id", "component_id", "unit"]
    /// The units `logged_units` may name, as `contracts/journal-export/v6.schema.json` lists them.
    static let loggedUnitSymbols: Set<String> = ["tsp", "tbsp", "cup", "fl oz"]
}

/// The keys each object in a version 4 export has, taken from `contracts/journal-export/v4.schema.json`.
///
/// Version 4 is version 3 with `saved_meals` at the root, each a saved meal whose items have a favorite's keys.
enum JournalImportV4Keys {
    static let root: Set<String> = JournalImportV3Keys.root.union(["saved_meals"])
    static let intake = JournalImportV3Keys.intake
    static let revision = JournalImportV3Keys.revision
    static let provenance = JournalImportV3Keys.provenance
    static let component = JournalImportV3Keys.component
    static let tombstone = JournalImportV3Keys.tombstone
    static let favorite = JournalImportV3Keys.favorite
    static let savedMeal: Set<String> = ["id", "name", "meal", "items"]
}

/// Restores a journal export into an empty journal: the entries with their whole revision history, the
/// tombstones of deleted entries and the favorites.
///
/// An imported entry is history, not something new to deliver, so an import writes no outbox operation
/// and no projection: sending yesterday's breakfast to Health again because a phone was replaced would
/// be a delivery, and this is not one. The ids, the timestamps and the revision numbers are the ones the
/// file carries, so a restore does not renumber anything or move an entry to a new instant.
public enum JournalImporter {
    /// Reads `data` and writes it into `store`, and into `favorites` and `savedMeals` when the document needs
    /// them.
    ///
    /// The whole document is read and checked before the first row is written, so a file that is malformed,
    /// from a version this build does not read, or internally inconsistent changes nothing.
    ///
    /// The journal is written first, in one save that queues no delivery work, then the saved meals and the
    /// favorites (the second phase). When a second-phase write fails, the saved meals list is emptied again and
    /// a narrow undo puts the journal back if its rows are untouched. If a concurrent write means that undo
    /// would throw away somebody's work, a typed partial outcome reports how many imported rows may remain
    /// rather than mislabeling the file as corrupt. Saved meals are restored only into an empty list.
    ///
    /// A restore the app was stopped in after the journal's save is finished by importing the same file again:
    /// a flag beside the journal store names the file, and only the second phase's unwritten parts are written
    /// (#118). One import
    /// runs at a time; another started meanwhile is refused as `notEmpty`, as it would be once the first one's
    /// journal is written.
    public static func importExport(
        _ data: Data, into store: JournalStore, favorites: FavoritesStore?,
        savedMeals: JournalSavedMealsStore? = nil, goals: GoalStore? = nil, medications: MedicationStore? = nil,
        recipes: RecipeStore? = nil, limits: JournalImportLimits = .default
    ) throws -> JournalImportSummary {
        try limits.validate(data)
        let document = try readDocument(data)
        let plan = try makePlan(document)
        guard let journal = store as? JournalRestoreTarget else {
            throw JournalImportError.corrupt("this journal store cannot be restored into")
        }
        // A document that carries favorites needs somewhere to put them. The favorites store is optional and
        // the screen can be built without one, so this is refused before anything is written rather than
        // reported as a success that quietly dropped them.
        let favoritesTarget: FavoritesRestoreTarget?
        if plan.favorites.isEmpty {
            favoritesTarget = nil
        } else {
            guard let favorites, let target = favorites as? FavoritesRestoreTarget else {
                throw JournalImportError.corrupt(
                    "the export carries \(plan.favorites.count) favorites and no favorites store was given")
            }
            favoritesTarget = target
        }
        // The same holds for saved meals, from version 4.
        let savedMealsTarget: JournalSavedMealsStore?
        if plan.savedMeals.isEmpty {
            savedMealsTarget = nil
        } else {
            guard let savedMeals else {
                throw JournalImportError.corrupt(
                    "the export carries \(plan.savedMeals.count) saved meals and no saved meals store was given")
            }
            savedMealsTarget = savedMeals
        }
        // The same holds for goals, from version 8.
        let goalsTarget: GoalStore?
        if plan.goals.isEmpty {
            goalsTarget = nil
        } else {
            guard let goals else {
                throw JournalImportError.corrupt(
                    "the export carries \(plan.goals.count) goals and no goals store was given")
            }
            goalsTarget = goals
        }
        // The same holds for the medication log, from version 9: rows with no medication store are refused before anything is written.
        let medicationsTarget: MedicationStore?
        if plan.medications.isEmpty && plan.medicationDoses.isEmpty {
            medicationsTarget = nil
        } else {
            guard let medications else {
                throw JournalImportError.corrupt(
                    "the export carries \(plan.medications.count) medications and \(plan.medicationDoses.count) doses and no medication store was given")
            }
            medicationsTarget = medications
        }
        // And for recipes, from version 11.
        let recipesTarget: RecipeStore?
        if plan.recipes.isEmpty {
            recipesTarget = nil
        } else {
            guard let recipes else {
                throw JournalImportError.corrupt(
                    "the export carries \(plan.recipes.count) recipes and no recipe store was given")
            }
            recipesTarget = recipes
        }
        var recipesWritten = 0
        // The goals this restore wrote, from any run, as the receipt's ledger holds them. Set once the goals are done.
        var goalsWritten = 0
        // The medication rows this restore wrote, from any run, as the receipt's ledger holds them. Set once they are done.
        var medicationsWritten = MedicationRestoreSet()

        // **One import at a time.** The flag below belongs to the run that wrote it, and a second import running
        // alongside could resume over a journal the first is about to undo, or clear a flag the first still
        // needs. A second import is refused at once rather than queued: it would be refused as `notEmpty` as soon
        // as the first one's journal is written, and waiting here would hold its caller for as long as the
        // first takes.
        guard importLock.try() else { throw JournalImportError.notEmpty }
        defer { importLock.unlock() }

        // The second phase is everything written after the journal: the saved meals, then the favorites. The
        // flag below covers it whenever it has anything to write.
        let hasSecondPhase = favoritesTarget != nil || savedMealsTarget != nil || goalsTarget != nil || medicationsTarget != nil
            || recipesTarget != nil
        let progress = hasSecondPhase ? store as? JournalRestoreProgress : nil
        let digest = fileDigest(data)
        // A file with no entries and no deleted ones writes nothing to the journal, so a stop after its saved meals
        // leaves an empty journal; the flag naming this file is then what says a restore of it is unfinished.
        let writesJournal = !plan.entries.isEmpty || !plan.tombstones.isEmpty
        var resumesEmptyJournal = false
        if !writesJournal, let progress { resumesEmptyJournal = try progress.restoreInProgressDigest() == digest }
        if try journalHoldsAnything(store) || resumesEmptyJournal {
            // **A restore of this same file that the app stopped after its journal's save is finished (#118).**
            // The flag beside the store names the file whose journal was written and whose second phase was not
            // finished, and the journal has to hold exactly that file's journal: a flag left by a stop before
            // the journal's save, with entries logged since, is not taken for one. Only what the second phase
            // has not yet written is written. The flag stays until it is, so a failure here can be retried the
            // same way. Anything else in a journal that is not empty is refused as before, and the flag is left
            // alone: it is not this run's. An import of the same file still running in parallel writes the same
            // rows, so the overlap writes identical rows twice at most; nothing here is read back from the other.
            guard let progress, try progress.restoreInProgressDigest() == digest,
                  try journalHolds(plan, store: store)
            else { throw JournalImportError.notEmpty }
            // Each part of the second phase is one save that writes a receipt with it, so the receipt is the
            // durable record that the part happened. A part with no receipt must not have happened either: the
            // saved meals list must be empty, or hold exactly the file's meals (a stop between the list's write
            // and its receipt's), and none of the file's favorites may be on the phone.
            let savedMealsWritten = try savedMealsTarget.map { try $0.hasSavedMealsRestoreReceipt(digest) } ?? true
            if let savedMealsTarget, !savedMealsWritten {
                let present = try savedMealsTarget.journalSavedMeals()
                guard present.isEmpty || present == plan.savedMeals else { throw JournalImportError.savedMealsNotEmpty }
            }
            let favoritesWritten = try favoritesTarget.map { try $0.hasRestoreReceipt(digest) } ?? true
            if favoritesTarget != nil, !favoritesWritten {
                guard let favorites,
                      try Set(favorites.list().map(\.id)).isDisjoint(with: plan.favorites.map(\.id))
                else { throw JournalImportError.notEmpty }
            }
            // A flag that outlived every part of the second phase (a stop after the last save, before the flag
            // was cleared) is not an unfinished restore, however much of it was deleted since.
            // The goals part is unfinished while its receipt is not marked done. With no receipt, the restore stopped
            // before recording, so it is unfinished while a goal it would set is still missing.
            var goalsPending = false
            if let goalsTarget {
                switch try goalsTarget.goalRestoreReceiptDone(digest) {
                case .some(let done): goalsPending = !done
                case .none:
                    // A read that fails is a failed resume, not a goal that is missing.
                    for goal in plan.goals where try goalsTarget.goal(for: goal.nutrient) == nil {
                        goalsPending = true
                    }
                }
            }
            // Every part is written: a flag that outlived the whole restore (a stop after the last save, or a clear
            // that failed, #828) is not an unfinished restore, however much of it was deleted since. Nothing is written
            // again and the import is refused as already restored (#1172), but the flag is cleared now, so the cleanup the screen asked
            // the person to retry is finished and the file cannot later bring back rows deleted since.
            // The medication part is unfinished while its receipt is not marked done. With no receipt, it is unfinished while
            // a row it would write is still missing from the device.
            var medicationsPending = false
            if let medicationsTarget {
                switch try medicationReceiptDone(digest, in: medicationsTarget) {
                case .some(let done): medicationsPending = !done
                case .none:
                    let planned = try plannedMedications(plan, in: medicationsTarget)
                    medicationsPending = !(planned.medications.isEmpty && planned.doses.isEmpty)
                }
            }
            var recipesPending = false
            if let recipesTarget {
                if let existing = try recipesTarget.recipeRestoreReceipt(digest) {
                    recipesPending = !existing.done
                } else {
                    recipesPending = try !plannedRecipes(plan, in: recipesTarget).isEmpty
                }
            }
            if savedMealsWritten && favoritesWritten && !goalsPending && !medicationsPending && !recipesPending {
                try clearFlagAfterRestore(progress)
                try? favoritesTarget?.removeRestoreReceipt(digest)
                try? savedMealsTarget?.removeSavedMealsRestoreReceipt(digest)
                try? goalsTarget?.removeGoalRestoreReceipt(digest)
                try? medicationsTarget?.removeMedicationRestoreReceipt(digest)
                try? recipesTarget?.removeRecipeRestoreReceipt(digest)
                throw JournalImportError.alreadyRestored
            }
            if let savedMealsTarget, !savedMealsWritten {
                try savedMealsTarget.restoreJournalSavedMeals(plan.savedMeals, receipt: digest)
            }
            if let favoritesTarget, !favoritesWritten {
                try favoritesTarget.restore(plan.favorites, receipt: digest)
            }
            // Goals are add-only, so writing the missing ones again is safe whatever was written before the stop.
            // A receipt marked done means every goal was written already, so nothing is added again, even if the person
            // has since deleted one. A receipt not yet marked done names what the stopped run recorded, and resume adds
            // exactly those. No receipt means it never reached the goals, so the missing ones are recorded now, first.
            if let goalsTarget, try goalsTarget.goalRestoreReceiptDone(digest) != true {
                let recorded: [NutrientGoal]
                if let existing = try goalsTarget.goalRestoreReceipt(digest) {
                    recorded = existing
                } else {
                    recorded = try plan.goals.filter { try goalsTarget.goal(for: $0.nutrient) == nil }
                    try goalsTarget.recordGoalRestoreReceipt(digest, goals: recorded)
                }
                try addMissingGoals(recorded, into: goalsTarget, receipt: digest)
                try goalsTarget.markGoalRestoreReceiptDone(digest)
                // Every row is written by now, so a ledger that cannot be read is a cleanup to retry (#828).
                do { goalsWritten = try goalsTarget.goalRestoreWrittenGoals(digest).count } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            // Medications come after goals, add-only and by id: a receipt marked done means every row was written already, so
            // nothing is added again; a receipt not yet done names what the stopped run recorded, and resume adds exactly those.
            if let medicationsTarget, try medicationReceiptDone(digest, in: medicationsTarget) != true {
                let recorded: MedicationRestoreSet
                if let existing = try medicationReceipt(digest, in: medicationsTarget) {
                    recorded = existing
                } else {
                    recorded = try plannedMedications(plan, in: medicationsTarget)
                    try medicationsTarget.recordMedicationRestoreReceipt(digest, planned: recorded)
                }
                try addMissingMedications(recorded, names: plan, into: medicationsTarget, receipt: digest)
                try medicationsTarget.markMedicationRestoreReceiptDone(digest)
            }
            // Every row is written by now, so a ledger that cannot be read is a cleanup to retry, not a bad file (#828).
            if let medicationsTarget {
                do { medicationsWritten = try medicationsTarget.medicationRestoreWritten(digest) } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            // Recipes are add-when-absent by id, under the same receipt rule as goals.
            if let recipesTarget {
                if try recipesTarget.recipeRestoreReceipt(digest)?.done != true {
                    try addMissingRecipes(plan, into: recipesTarget, receipt: digest)
                    try recipesTarget.markRecipeRestoreReceiptDone(digest)
                }
                do { recipesWritten = try recipesTarget.recipeRestoreReceipt(digest)?.written.count ?? 0 } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            // A flag that outlived a finished resume would let a later import of this file write rows the
            // person deleted since, so a failure to clear it is reported rather than swallowed.
            try clearFlagAfterRestore(progress)
            // The flag is gone, so the receipts have nothing left to answer; one left by a stop here is harmless.
            try? favoritesTarget?.removeRestoreReceipt(digest)
            try? savedMealsTarget?.removeSavedMealsRestoreReceipt(digest)
            try? goalsTarget?.removeGoalRestoreReceipt(digest)
            try? medicationsTarget?.removeMedicationRestoreReceipt(digest)
            try? recipesTarget?.removeRecipeRestoreReceipt(digest)
            return summary(
                of: plan, goals: goalsWritten, medications: medicationsWritten.medications.count,
                medicationDoses: medicationsWritten.doses.count, recipes: recipesWritten)
        }

        // Saved meals are restored only into an empty list: merging a file's meals into the phone's would have
        // to choose between two meals of one name, and a restore does not choose. A version 4 file states the
        // whole list, an empty one included, so it is refused over a phone that keeps any. The store checks again
        // as it writes, so a meal saved in another window meanwhile is not overwritten.
        if document.schemaVersion >= 4, let savedMeals, try !savedMeals.journalSavedMeals().isEmpty {
            throw JournalImportError.savedMealsNotEmpty
        }
        // The journal is empty, so any flag found is stale and this run's own replaces it. It goes down before
        // the journal's save, so a stop after that save leaves it behind. A flag that cannot be written only
        // loses the resume; the import itself goes ahead as before.
        try? progress?.markRestoreInProgress(fileDigest: digest)
        // The store refuses a journal that is not empty, and refuses it from inside this same transaction,
        // so the check and the inserts cannot be pulled apart by another write.
        let receipt: JournalRestoreReceipt
        do {
            receipt = try journal.restore(plan)
        } catch {
            // The journal wrote nothing, so there is nothing to resume.
            try? progress?.clearRestoreInProgress()
            throw error
        }
        if hasSecondPhase {
            var savedMealsWritten = false
            // Set once the recipe receipt is this run's own, so a rollback never acts on a finished restore's receipt.
            var recipesStarted = false
            do {
                // Goals first, add-only and write-ahead: the goals this restore will set are recorded under its receipt
                // before the first is written, so a stop after the record can be finished or undone from the record.
                // A receipt already on the store names what a stopped run recorded, so it is reused: recomputing the missing
                // goals from the store would add back one the person has since deleted.
                if let goalsTarget {
                    let recorded: [NutrientGoal]
                    if let existing = try goalsTarget.goalRestoreReceipt(digest) {
                        recorded = existing
                    } else {
                        recorded = try plan.goals.filter { try goalsTarget.goal(for: $0.nutrient) == nil }
                        try goalsTarget.recordGoalRestoreReceipt(digest, goals: recorded)
                    }
                    try addMissingGoals(recorded, into: goalsTarget, receipt: digest)
                }
                // Medications come after goals, with the same write-ahead: the rows are recorded under the receipt before the
                // first is written, and a receipt already on the store is reused, so a row the person deleted is not added back.
                // A receipt already marked done belongs to a restore of this file that finished and could not remove it
                // (the removal is best effort). It is not this run's: it is removed, so the rows are planned from the
                // device and an undo of this run never removes rows that finished restore wrote.
                if let medicationsTarget {
                    if try medicationReceiptDone(digest, in: medicationsTarget) == true {
                        try medicationsTarget.removeMedicationRestoreReceipt(digest)
                    }
                    let recorded: MedicationRestoreSet
                    if let existing = try medicationReceipt(digest, in: medicationsTarget) {
                        recorded = existing
                    } else {
                        recorded = try plannedMedications(plan, in: medicationsTarget)
                        try medicationsTarget.recordMedicationRestoreReceipt(digest, planned: recorded)
                    }
                    try addMissingMedications(recorded, names: plan, into: medicationsTarget, receipt: digest)
                }
                // Recipes, write-ahead like the goals. A receipt already marked done belongs to a finished restore of this
                // file, so it is removed rather than undone by this run.
                if let recipesTarget {
                    if try recipesTarget.recipeRestoreReceipt(digest)?.done == true {
                        try recipesTarget.removeRecipeRestoreReceipt(digest)
                    }
                    recipesStarted = true
                    try addMissingRecipes(plan, into: recipesTarget, receipt: digest)
                }
                // Saved meals first: a replace of an empty list can be written again, so a resume after a stop
                // between the two saves only has the favorites left to write.
                if let savedMealsTarget {
                    try savedMealsTarget.restoreJournalSavedMeals(plan.savedMeals, receipt: digest)
                    savedMealsWritten = true
                }
                if let favoritesTarget { try favoritesTarget.restore(plan.favorites, receipt: digest) }
            } catch let secondPhaseFailure {
                // The journal is undone or reported as partial, so there is no unfinished restore of this file
                // to finish, and a flag left here could only be misread later.
                // A removal that failed leaves a goal receipt behind, so the flag stays set for a resume to finish it.
                var keepFlag = false
                defer { if !keepFlag { try? progress?.clearRestoreInProgress() } }
                // Saved meals come back first. A meal the phone keeps stops the rest, and the flag stays set, so a
                // re-import of this file finishes the job add-only.
                var savedMealsLeft = false
                if let savedMealsTarget, savedMealsWritten {
                    do { try savedMealsTarget.clearRestoredSavedMeals(plan.savedMeals) } catch { savedMealsLeft = true }
                }
                let retainedIntakes = receipt.intakes.filter { $0.lifecycle == .active }.count
                let retainedTombstones = receipt.intakes.filter { $0.lifecycle == .deleted }.count
                if savedMealsLeft {
                    keepFlag = true
                    throw JournalImportError.partialRestore(
                        retainedIntakes: retainedIntakes, retainedTombstones: retainedTombstones)
                }
                // The journal is undone next. A failed undo keeps the flag and touches no goal.
                do {
                    try journal.undoRestore(receipt)
                } catch {
                    // A failed undo may have removed some entries, so the count is read from the journal, not the receipt.
                    keepFlag = true
                    let remaining = retainedCounts(in: store)
                    throw JournalImportError.partialRestore(
                        retainedIntakes: remaining?.intakes, retainedTombstones: remaining?.tombstones)
                }
                // Goals come last, and only the ones this run wrote. A goal that cannot be removed keeps its receipt and the flag.
                // Every goal this restore wrote, from any run, is in the receipt's ledger, so the undo removes exactly those.
                // A ledger that cannot be read leaves the goals unknown, which keeps the flag.
                var goalsLeft = false
                if let goalsTarget {
                    if let written = try? goalsTarget.goalRestoreWrittenGoals(digest) {
                        goalsLeft = !undoGoals(written, in: goalsTarget)
                    } else {
                        goalsLeft = true
                    }
                }
                // The journal undo above succeeded, so no entry of this file remains to be counted.
                if goalsLeft {
                    keepFlag = true
                    throw JournalImportError.partialRestore(retainedIntakes: 0, retainedTombstones: 0)
                }
                // A receipt that cannot be removed keeps the flag, so a resume can still finish or clear it.
                do { try goalsTarget?.removeGoalRestoreReceipt(digest) } catch {
                    keepFlag = true
                    throw JournalImportError.partialRestore(retainedIntakes: 0, retainedTombstones: 0)
                }
                // Medications come last of the three, and only the rows this run wrote. A row that cannot be removed keeps its
                // receipt and the flag. A ledger that cannot be read leaves the rows unknown, which keeps the flag: the next
                // import of the file then finds the receipt unreadable, removes it and finishes the restore add-only.
                var medicationsLeft = false
                if let medicationsTarget {
                    if let written = try? medicationsTarget.medicationRestoreWritten(digest) {
                        medicationsLeft = !undoMedications(written, in: medicationsTarget, receipt: digest)
                    } else {
                        medicationsLeft = true
                    }
                }
                if medicationsLeft {
                    keepFlag = true
                    throw JournalImportError.partialRestore(retainedIntakes: 0, retainedTombstones: 0)
                }
                do { try medicationsTarget?.removeMedicationRestoreReceipt(digest) } catch {
                    keepFlag = true
                    throw JournalImportError.partialRestore(retainedIntakes: 0, retainedTombstones: 0)
                }
                // Recipes: only the ones this run wrote, and only while unchanged. One that stays keeps the receipt and flag.
                if let recipesTarget, recipesStarted {
                    let kept: Int
                    do {
                        kept = try undoRecipes(plan, in: recipesTarget, receipt: digest)
                        if kept == 0 { try recipesTarget.removeRecipeRestoreReceipt(digest) }
                    } catch {
                        keepFlag = true
                        throw JournalImportError.partialRestore(retainedIntakes: 0, retainedTombstones: 0)
                    }
                    if kept > 0 {
                        keepFlag = true
                        throw JournalImportError.partialRestore(
                            retainedIntakes: 0, retainedTombstones: 0, retainedRecipes: kept)
                    }
                }
                // A saved meal the phone keeps is not a transient failure: a retry meets the same meal, so its own message stays.
                if case JournalImportError.savedMealsNotEmpty = secondPhaseFailure { throw secondPhaseFailure }
                // The undo ran and left nothing behind, so the person is told nothing was imported, not that the file was bad.
                throw JournalImportError.rolledBack
            }
            // The goals are all written, so the receipt is marked done before the flag clears: a resume that still finds
            // the flag then adds nothing, even after the person has deleted a goal. A failed mark keeps the flag, so the
            // restore is finished from its receipt rather than re-derived from the store.
            try goalsTarget?.markGoalRestoreReceiptDone(digest)
            // Counted before the receipt is removed, since the ledger lives in it.
            // Every row is written by now, so a ledger that cannot be read is a cleanup to retry, not a bad file (#828).
            if let goalsTarget {
                do { goalsWritten = try goalsTarget.goalRestoreWrittenGoals(digest).count } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            // The medication rows are all written, so the receipt is marked done before the flag clears, as the goals' is.
            try medicationsTarget?.markMedicationRestoreReceiptDone(digest)
            if let medicationsTarget {
                do { medicationsWritten = try medicationsTarget.medicationRestoreWritten(digest) } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            if let recipesTarget {
                try recipesTarget.markRecipeRestoreReceiptDone(digest)
                do { recipesWritten = try recipesTarget.recipeRestoreReceipt(digest)?.written.count ?? 0 } catch {
                    throw JournalImportError.cleanupIncomplete
                }
            }
            // A flag that cannot be cleared is reported rather than swallowed. It cannot start a resume over this
            // second phase: every part of it now has its receipt.
            // The restore itself is complete, so a flag that cannot be cleared is reported as its own outcome, not as a
            // failed import: the person's rows are there and a retry would only find them.
            do { try progress?.clearRestoreInProgress() } catch { throw JournalImportError.cleanupIncomplete }
            try? favoritesTarget?.removeRestoreReceipt(digest)
            try? savedMealsTarget?.removeSavedMealsRestoreReceipt(digest)
            try? goalsTarget?.removeGoalRestoreReceipt(digest)
            try? medicationsTarget?.removeMedicationRestoreReceipt(digest)
            try? recipesTarget?.removeRecipeRestoreReceipt(digest)
        }
        return summary(
            of: plan, goals: goalsWritten, medications: medicationsWritten.medications.count,
            medicationDoses: medicationsWritten.doses.count, recipes: recipesWritten)
    }

    private static let importLock = NSLock()

    /// Whether the journal holds this plan's journal and nothing else: the same live intakes, field for field,
    /// with the same revisions, and the same deleted ones.
    static func journalHolds(_ plan: JournalRestorePlan, store: JournalStore) throws -> Bool {
        let active = try store.activeIntakes()
        let planned = Dictionary(
            plan.entries.map { ($0.intake.id, $0.intake) }, uniquingKeysWith: { first, _ in first })
        guard active.count == plan.entries.count, active.allSatisfy({ planned[$0.id] == $0 }) else { return false }
        for entry in plan.entries {
            guard try store.revisions(of: entry.intake.id).sorted(by: { $0.number < $1.number }) == entry.revisions
            else { return false }
        }
        let deleted = try (store as? JournalTombstoneSource)?.deletedIntakes() ?? []
        return Set(deleted.map(\.id)) == Set(plan.tombstones.map(\.id)) && deleted.count == plan.tombstones.count
    }

    /// Clears the restore flag once every row is written. A failed clear is the restore that finished but could
    /// not clean up (#828), not a bad file, so it is reported as `cleanupIncomplete`.
    private static func clearFlagAfterRestore(_ progress: JournalRestoreProgress) throws {
        do {
            try progress.clearRestoreInProgress()
        } catch {
            throw JournalImportError.cleanupIncomplete
        }
    }

    private static func summary(
        of plan: JournalRestorePlan, goals: Int, medications: Int = 0, medicationDoses: Int = 0, recipes: Int = 0
    ) -> JournalImportSummary {
        JournalImportSummary(
            intakes: plan.entries.count,
            revisions: plan.entries.reduce(0) { $0 + $1.revisions.count },
            tombstones: plan.tombstones.count,
            favorites: plan.favorites.count,
            products: plan.products.count,
            savedMeals: plan.savedMeals.count,
            keptOutOfLibrary: plan.entries.reduce(0) { count, entry in
                count + (plan.keptOutOfLibrary.contains(entry.intake.id) ? 1 : 0)
            }, goals: goals, medications: medications, medicationDoses: medicationDoses,
            recipes: recipes)
    }

    /// Whether the journal holds any intake, live or deleted.
    private static func journalHoldsAnything(_ store: JournalStore) throws -> Bool {
        if try !store.activeIntakes().isEmpty { return true }
        return try !((store as? JournalTombstoneSource)?.deletedIntakes().isEmpty ?? true)
    }

    /// The SHA-256 of the file's bytes as lowercase hex, which is how the restore flag names the file.
    static func fileDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Reading

    /// The document, after the version has been checked by hand.
    ///
    /// The version is read from the raw JSON first, so a file from a newer build is refused as such even
    /// when its other fields would not decode. Refusing by version rather than by shape is the whole
    /// point of `schema_version`: a reader that does not know what a field means would otherwise hand
    /// back a journal with parts of it silently dropped.
    static func readDocument(_ data: Data) throws -> JournalExport {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw JournalImportError.malformed("the file is not a JSON object")
        }
        guard let declared = schemaVersion(in: root),
              JournalExport.readableSchemaVersions.contains(declared)
        else {
            throw JournalImportError.unsupportedVersion
        }
        var bytes = data
        if root["schema_version"] is String {
            // A file that spells the version as "1" names a version this build reads, so only the
            // spelling differs. The decoder wants the number the export writes, so that one field is set
            // to it and the document is decoded from that.
            root["schema_version"] = declared
            guard let rewritten = try? JSONSerialization.data(withJSONObject: root) else {
                throw JournalImportError.malformed("the file could not be read again after its version was checked")
            }
            bytes = rewritten
        }
        // The shape is checked before anything is decoded, because a decoder cannot see either kind of
        // difference: it ignores a key the schema does not define, and it reads a required-but-nullable key
        // that is absent the same as one written as an explicit null. A file that breaks the contract is a
        // malformed file, refused here rather than half-understood below.
        try validateShape(root, version: declared)
        do {
            return try JournalExporter.decode(bytes)
        } catch {
            // The version and the shape are already known to be this build's, so whatever the decoder
            // objected to now is a value rather than the document's structure.
            throw JournalImportError.malformed("\(error)")
        }
    }

    /// Checks a document against the key rules the schema of the version it declares states, at every
    /// level that schema defines.
    ///
    /// Every object must carry exactly the keys its shape defines: no unknown key, because a reader that
    /// does not know what a field means drops it and the next export writes the file without it; and no
    /// missing key, because a required-but-nullable one that is absent is a document the schema does not
    /// describe, even though it decodes to the same value.
    ///
    /// The version decides the sets, and it is the whole of what it decides: version 2 is version 1 with
    /// `kind` added to a provenance, so a version 1 document is still a document this build reads, and a
    /// `kind` in one is as unknown a key as any other.
    static func validateShape(_ root: [String: Any], version: Int) throws {
        let provenanceKeys = version >= 2 ? JournalImportV2Keys.provenance : JournalImportV1Keys.provenance
        let revisionKeys = version >= 3 ? JournalImportV3Keys.revision : JournalImportV1Keys.revision
        let rootKeys = version >= 11 ? JournalImportV11Keys.root : version >= 9 ? JournalImportV9Keys.root : version >= 8 ? JournalImportV8Keys.root : version >= 6 ? JournalImportV6Keys.root : version >= 5 ? JournalImportV5Keys.root : version >= 4 ? JournalImportV4Keys.root : JournalImportV1Keys.root
        try checkObject(root, keys: rootKeys, path: "$", version: version)
        try checkMinimumLengthOne(root, keys: ["app_version"], path: "$", version: version)
        for (index, item) in try objects(root["intakes"], path: "$.intakes").enumerated() {
            let path = "$.intakes[\(index)]"
            let intake = try object(item, path: path)
            try checkObject(intake, keys: JournalImportV1Keys.intake, path: path, version: version)
            try checkMinimumLengthOne(intake, keys: ["category", "time_zone"], path: path, version: version)
            let revisionList = try objects(intake["revisions"], path: "\(path).revisions")
            guard !revisionList.isEmpty else {
                throw JournalImportError.malformed("\(path).revisions must contain at least one revision")
            }
            for (revisionIndex, revisionItem) in revisionList.enumerated() {
                let revisionPath = "\(path).revisions[\(revisionIndex)]"
                let revision = try object(revisionItem, path: revisionPath)
                try checkObject(revision, keys: revisionKeys, path: revisionPath, version: version)
                if version >= 3 {
                    try checkMinimumLengthOne(revision, keys: ["time_zone"], path: revisionPath, version: version)
                }
                if let provenance = revision["provenance"], !(provenance is NSNull) {
                    let provenancePath = "\(revisionPath).provenance"
                    let provenanceFields = try object(provenance, path: provenancePath)
                    try checkObject(
                        provenanceFields, keys: provenanceKeys, path: provenancePath, version: version)
                    try checkProvenanceMinimumLengths(
                        provenanceFields, path: provenancePath, version: version)
                }
                let componentList = try objects(
                    revision["components"], path: "\(revisionPath).components")
                guard !componentList.isEmpty else {
                    throw JournalImportError.malformed(
                        "\(revisionPath).components must contain at least one component")
                }
                try checkComponents(revision["components"], path: "\(revisionPath).components", version: version)
            }
        }
        let tombstoneList = try objects(root["tombstones"], path: "$.tombstones")
        for (index, item) in tombstoneList.enumerated() {
            let path = "$.tombstones[\(index)]"
            try checkObject(
                try object(item, path: path), keys: JournalImportV1Keys.tombstone, path: path, version: version)
            try checkMinimumLengthOne(
                try object(item, path: path), keys: ["time_zone"], path: path, version: version)
        }
        let favoriteList = try objects(root["favorites"], path: "$.favorites")
        for (index, item) in favoriteList.enumerated() {
            let path = "$.favorites[\(index)]"
            var favorite = try object(item, path: path)
            // From version 10 a favorite may carry `kept_out_of_library`, written only when true. It is a Bool and is
            // checked here; any earlier version still refuses it as a key the schema does not define.
            if version >= 10, let kept = favorite["kept_out_of_library"] {
                guard isJSONBoolean(kept) else {
                    throw JournalImportError.malformed("\(path).kept_out_of_library must be true or false")
                }
                favorite["kept_out_of_library"] = nil
            }
            try checkObject(favorite, keys: JournalImportV1Keys.favorite, path: path, version: version)
            try checkMinimumLengthOne(
                favorite, keys: ["id", "display_name", "category"], path: path, version: version)
            try checkComponents(favorite["components"], path: "\(path).components", version: version)
        }
        if version >= 8 {
            for (index, item) in try objects(root["goals"], path: "$.goals").enumerated() {
                let path = "$.goals[\(index)]"
                try checkObject(
                    try object(item, path: path), keys: JournalImportV8Keys.goal, path: path, version: version)
            }
        }
        if version >= 9 {
            for (index, item) in try objects(root["medications"], path: "$.medications").enumerated() {
                let path = "$.medications[\(index)]"
                let medication = try object(item, path: path)
                try checkObject(medication, keys: JournalImportV9Keys.medication, path: path, version: version)
                try checkMinimumLengthOne(medication, keys: ["id", "name"], path: path, version: version)
            }
            for (index, item) in try objects(root["medication_doses"], path: "$.medication_doses").enumerated() {
                let path = "$.medication_doses[\(index)]"
                let dose = try object(item, path: path)
                try checkObject(dose, keys: JournalImportV9Keys.medicationDose, path: path, version: version)
                try checkMinimumLengthOne(dose, keys: ["id", "medication_id", "time_zone"], path: path, version: version)
            }
        }
        if version >= 11 { try checkRecipes(root["recipes"], version: version) }
        if version >= 6 {
            for (index, item) in try objects(root["logged_units"], path: "$.logged_units").enumerated() {
                let path = "$.logged_units[\(index)]"
                try checkObject(
                    try object(item, path: path), keys: JournalImportV6Keys.loggedUnit, path: path, version: version)
            }
        }
        if version >= 5 {
            guard root["kept_out_of_library"] is [String] else {
                throw JournalImportError.malformed("$.kept_out_of_library must be a list of intake ids")
            }
        }
        if version >= 4 {
            for (index, item) in try objects(root["saved_meals"], path: "$.saved_meals").enumerated() {
                let path = "$.saved_meals[\(index)]"
                let savedMeal = try object(item, path: path)
                try checkObject(savedMeal, keys: JournalImportV4Keys.savedMeal, path: path, version: version)
                try checkMinimumLengthOne(savedMeal, keys: ["id", "name"], path: path, version: version)
                for (itemIndex, mealItem) in try objects(savedMeal["items"], path: "\(path).items").enumerated() {
                    let itemPath = "\(path).items[\(itemIndex)]"
                    let template = try object(mealItem, path: itemPath)
                    var templateFields = template
                    if version >= 10, let kept = templateFields["kept_out_of_library"] {
                        guard isJSONBoolean(kept) else {
                            throw JournalImportError.malformed("\(itemPath).kept_out_of_library must be true or false")
                        }
                        templateFields["kept_out_of_library"] = nil
                    }
                    try checkObject(templateFields, keys: JournalImportV4Keys.favorite, path: itemPath, version: version)
                    try checkMinimumLengthOne(
                        template, keys: ["id", "display_name", "category"], path: itemPath, version: version)
                    try checkComponents(template["components"], path: "\(itemPath).components", version: version)
                }
            }
        }
        let productList = try objects(root["products"], path: "$.products")
        for (index, item) in productList.enumerated() {
            let path = "$.products[\(index)]"
            let provenance = try object(item, path: path)
            try checkObject(provenance, keys: provenanceKeys, path: path, version: version)
            try checkProvenanceMinimumLengths(provenance, path: path, version: version)
        }
    }

    private static func checkRecipes(_ value: Any?, version: Int) throws {
        for (index, item) in try objects(value, path: "$.recipes").enumerated() {
            let path = "$.recipes[\(index)]"
            let recipe = try object(item, path: path)
            try checkObject(recipe, keys: JournalImportV11Keys.recipe, path: path, version: version)
            try checkMinimumLengthOne(recipe, keys: ["recipe_id"], path: path, version: version)
            for (versionIndex, versionItem) in try objects(recipe["versions"], path: "\(path).versions").enumerated() {
                let versionPath = "\(path).versions[\(versionIndex)]"
                let fields = try object(versionItem, path: versionPath)
                try checkObject(fields, keys: JournalImportV11Keys.version, path: versionPath, version: version)
                try checkObject(
                    try object(fields["yield"] ?? NSNull(), path: "\(versionPath).yield"),
                    keys: JournalImportV11Keys.yield, path: "\(versionPath).yield", version: version)
                let ingredients = try objects(fields["ingredients"], path: "\(versionPath).ingredients")
                for (ingredientIndex, ingredientItem) in ingredients.enumerated() {
                    let ingredientPath = "\(versionPath).ingredients[\(ingredientIndex)]"
                    let ingredient = try object(ingredientItem, path: ingredientPath)
                    try checkObject(
                        ingredient, keys: JournalImportV11Keys.ingredient, path: ingredientPath, version: version)
                    let nutrients = try objects(ingredient["nutrients"], path: "\(ingredientPath).nutrients")
                    for (nutrientIndex, nutrient) in nutrients.enumerated() {
                        let nutrientPath = "\(ingredientPath).nutrients[\(nutrientIndex)]"
                        try checkObject(
                            try object(nutrient, path: nutrientPath), keys: JournalImportV11Keys.nutrient,
                            path: nutrientPath, version: version)
                    }
                }
            }
        }
    }

    private static func checkComponents(_ value: Any?, path: String, version: Int) throws {
        let list = try objects(value, path: path)
        for (index, item) in list.enumerated() {
            let componentPath = "\(path)[\(index)]"
            // hydration_percent arrived in version 7; a version 6 component with it is an unknown key.
            let keys = version >= 7 ? JournalImportV1Keys.component.union(["hydration_percent"]) : JournalImportV1Keys.component
            try checkObject(
                try object(item, path: componentPath), keys: keys, path: componentPath,
                version: version)
            try checkMinimumLengthOne(
                try object(item, path: componentPath), keys: ["unit"], path: componentPath, version: version)
        }
    }

    private static func checkProvenanceMinimumLengths(
        _ fields: [String: Any], path: String, version: Int
    ) throws {
        try checkMinimumLengthOne(
            fields,
            keys: ["snapshot_id", "product_id", "name", "label_basis", "catalog_origin", "catalog_version"],
            path: path, version: version)
    }

    /// JSON Schema's minLength counts characters, and every constrained string here has a minimum of one.
    /// Type checks remain the decoder's job; this pass only refuses an empty string where the schema does.
    private static func checkMinimumLengthOne(
        _ fields: [String: Any], keys: Set<String>, path: String, version: Int
    ) throws {
        for key in keys.sorted() where (fields[key] as? String)?.isEmpty == true {
            throw JournalImportError.malformed(
                "\(path).\(key) is empty, but the version \(version) schema requires at least one character")
        }
    }

    /// One list, whose every item is an object. The items are checked here so that a list holding a string
    /// or a number is refused as the wrong shape rather than read as an object with no keys.
    private static func objects(_ value: Any?, path: String) throws -> [Any] {
        guard let list = value as? [Any] else {
            throw JournalImportError.malformed("\(path) is not a list")
        }
        for (index, item) in list.enumerated() where !(item is [String: Any]) {
            throw JournalImportError.malformed("\(path)[\(index)] is not an object")
        }
        return list
    }

    private static func object(_ value: Any, path: String) throws -> [String: Any] {
        guard let fields = value as? [String: Any] else {
            throw JournalImportError.malformed("\(path) is not an object")
        }
        return fields
    }

    /// The keys of one object, against the keys its shape defines. They are walked in order, so the message
    /// names the first one that is wrong rather than whichever the dictionary happened to hash to. The
    /// version it was checked against is named in the message, because "a key this build does not know"
    /// is a different thing in a version 1 document and in a version 2 one.
    /// JSONSerialization hands back 0 and 1 as numbers that also bridge to Bool, so the JSON type is checked.
    private static func isJSONBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func checkObject(
        _ fields: [String: Any], keys: Set<String>, path: String, version: Int
    ) throws {
        for key in fields.keys.sorted() where !keys.contains(key) {
            throw JournalImportError.malformed(
                "\(path) has \(key), which the version \(version) schema does not define")
        }
        // An explicit null is a value, so a required-but-nullable key written as null is present. Only a key
        // that is not there at all is refused.
        for key in keys.sorted() where fields[key] == nil {
            throw JournalImportError.malformed(
                "\(path) is missing \(key), which the version \(version) schema requires")
        }
    }

    /// The version the document declares, or nil when it does not declare one this build can read. The
    /// export writes the number 1; a file that spells the same version as `"1"` is accepted, and anything
    /// else, a missing key included, is refused rather than assumed to be this build's own.
    static func schemaVersion(in root: [String: Any]) -> Int? {
        guard let raw = root["schema_version"] else { return nil }
        if let number = raw as? Int { return number }
        if let text = raw as? String { return Int(text) }
        return nil
    }

    // MARK: Checking

    /// The whole document as the rows to write, checked. Nothing is written while this runs, so the first
    /// problem it finds leaves the journal exactly as it was.
    static func makePlan(_ document: JournalExport) throws -> JournalRestorePlan {
        var productsByID = try productIndex(document.products)

        var seenIntakeIDs = Set<String>()
        var entries: [JournalRestoreEntry] = []
        for exported in document.intakes {
            guard JournalValidation.isValidIntakeID(exported.id) else {
                throw JournalImportError.corrupt("\(exported.id) is not an intake id")
            }
            guard seenIntakeIDs.insert(exported.id).inserted else {
                throw JournalImportError.corrupt("the export lists \(exported.id) twice")
            }
            // A revision repeats the snapshot it used, so a file that carries one can be restored even if
            // its products list was trimmed. The provenance has to be the provenance of the snapshot the
            // revision names: a file that points at snapshot A and describes snapshot B is saying two
            // things at once, and honoring either of them alone would attach the wrong product to the
            // entry and quietly drop the other on the next export.
            for revision in exported.revisions {
                guard let provenance = revision.provenance else { continue }
                guard provenance.snapshotID == revision.productSnapshotID else {
                    throw JournalImportError.corrupt(
                        "revision \(revision.number) of \(exported.id) uses the product snapshot "
                            + "\(revision.productSnapshotID ?? "none") but carries the provenance of "
                            + "\(provenance.snapshotID)")
                }
                try merge(ProductDefinition(provenance: provenance), into: &productsByID)
            }

            var revisions: [IntakeRevision] = []
            for revision in exported.revisions {
                // A revision's own time is all or nothing: an instant with no zone, or a zone with no instant,
                // cannot say when the intake happened where the person was.
                switch (revision.occurredAt, revision.timeZoneIdentifier) {
                case (nil, nil):
                    break
                case (.some, .some(let zone)):
                    try checkTimeZone(zone, of: exported.id)
                default:
                    throw JournalImportError.corrupt(
                        "revision \(revision.number) of \(exported.id) has an occurred_at or a time_zone "
                            + "without the other")
                }
                if let snapshotID = revision.productSnapshotID, productsByID[snapshotID] == nil {
                    throw JournalImportError.corrupt(
                        "revision \(revision.number) of \(exported.id) uses the product snapshot "
                            + "\(snapshotID), which the export does not define")
                }
                revisions.append(
                    IntakeRevision(
                        intakeID: exported.id, number: revision.number,
                        components: try components(of: revision, in: exported.id),
                        productSnapshotID: revision.productSnapshotID, changeReason: revision.changeReason,
                        createdAt: revision.createdAt, occurredAt: revision.occurredAt,
                        timeZoneIdentifier: revision.timeZoneIdentifier))
            }
            // The revisions must read 1, 2, ... in order and the current one must be the last: an importer
            // that kept the file's order as it stands would write a history that reads as if time ran
            // backwards. This walks the revisions the file actually holds and compares each number with its
            // position, rather than building the range the file claims: a hand-edited current_revision of two
            // billion would otherwise turn into an enormous set of numbers to check two revisions against.
            guard exported.currentRevision > 0, !revisions.isEmpty,
                  exported.currentRevision == revisions.count,
                  revisions.indices.allSatisfy({ revisions[$0].number == $0 + 1 })
            else {
                throw JournalImportError.corrupt(
                    "\(exported.id) does not hold the revisions 1 to \(exported.currentRevision) in order")
            }
            try checkTimeZone(exported.timeZoneIdentifier, of: exported.id)
            entries.append(
                JournalRestoreEntry(
                    intake: Intake(
                        id: exported.id, category: exported.category, occurredAt: exported.occurredAt,
                        timeZoneIdentifier: exported.timeZoneIdentifier, meal: exported.meal,
                        note: exported.note, lifecycle: .active,
                        currentRevision: exported.currentRevision),
                    revisions: revisions))
        }

        var tombstones: [Intake] = []
        for tombstone in document.tombstones {
            guard JournalValidation.isValidIntakeID(tombstone.intakeID) else {
                throw JournalImportError.corrupt("\(tombstone.intakeID) is not an intake id")
            }
            guard tombstone.revision >= 1 else {
                throw JournalImportError.corrupt("\(tombstone.intakeID) has no revision to retract")
            }
            guard seenIntakeIDs.insert(tombstone.intakeID).inserted else {
                throw JournalImportError.corrupt(
                    "\(tombstone.intakeID) is both an entry and a tombstone in the same export")
            }
            // A tombstone carries the id, the revision it was deleted at, when it happened and where, which
            // is all a retraction needs. Its category is not in the file, and a deleted entry is never
            // listed, so the restored row carries an empty category rather than an invented one.
            try checkTimeZone(tombstone.timeZoneIdentifier, of: tombstone.intakeID)
            tombstones.append(
                Intake(
                    id: tombstone.intakeID, category: "", occurredAt: tombstone.occurredAt,
                    timeZoneIdentifier: tombstone.timeZoneIdentifier, lifecycle: .deleted,
                    currentRevision: tombstone.revision))
        }

        var favoriteIDs = Set<String>()
        var favorites: [FavoriteTemplate] = []
        for favorite in document.favorites {
            guard favoriteIDs.insert(favorite.id).inserted else {
                throw JournalImportError.corrupt("the export lists the favorite \(favorite.id) twice")
            }
            favorites.append(
                try restoredTemplate(favorite, named: "the favorite \(favorite.id)", products: productsByID))
        }

        let restored = try restoredMedications(document.medications, doses: document.medicationDoses)
        return JournalRestorePlan(
            entries: entries, tombstones: tombstones,
            products: productsByID.values.sorted { $0.snapshotID < $1.snapshotID }, favorites: favorites,
            savedMeals: try restoredSavedMeals(document.savedMeals, products: productsByID),
            keptOutOfLibrary: document.keptOutOfLibrary,
            keptFavoriteIDs: (document.favorites + document.savedMeals.flatMap(\.items))
                .filter(\.keptOutOfLibrary).map(\.id),
            loggedUnits: try restoredLoggedUnits(document.loggedUnits),
            goals: try restoredGoals(document.goals),
            medications: restored.medications, medicationDoses: restored.doses,
            recipes: try restoredRecipes(document.recipes))
    }

    /// The recipes a version 11 file carries. A recipe listed twice, with no versions, with numbers that do not
    /// rise from 1 or more, or with a value that breaks a recipe rule refuses the whole file.
    private static func restoredRecipes(_ items: [JournalExportRecipe]) throws -> [[RecipeVersion]] {
        var seen = Set<String>()
        return try items.map { item in
            guard !item.recipeID.isEmpty, !item.recipeID.hasPrefix("restore-receipt:"),
                  seen.insert(item.recipeID).inserted
            else { throw JournalImportError.corrupt("the export lists a recipe twice or with an id it cannot have") }
            let numbers = item.versions.map(\.number)
            // The bound keeps a hand-edited number from overflowing the next edit's `latest + 1`.
            guard let first = numbers.first, first >= 1, numbers.allSatisfy({ $0 <= 1_000_000 }), zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 })
            else { throw JournalImportError.corrupt("a recipe's versions are missing or out of order") }
            do { return try item.recipeVersions() } catch {
                throw JournalImportError.corrupt("a recipe version cannot be read")
            }
        }
    }

    /// The file's recipes the store does not know.
    static func plannedRecipes(_ plan: JournalRestorePlan, in store: RecipeStore) throws -> [[RecipeVersion]] {
        try plan.recipes.filter { try !store.hasRecipe(id: $0[0].recipeID) }
    }

    /// Writes the recipes the receipt still lists, recording it first when there is none. A recorded receipt is reused,
    /// so a recipe the person deleted since is not added back.
    static func addMissingRecipes(_ plan: JournalRestorePlan, into store: RecipeStore, receipt: String) throws {
        let recorded: [String]
        if let existing = try store.recipeRestoreReceipt(receipt) {
            recorded = existing.pending
        } else {
            recorded = try plannedRecipes(plan, in: store).map { $0[0].recipeID }
            try store.recordRecipeRestoreReceipt(receipt, recipeIDs: recorded)
        }
        let pending = Set(recorded)
        for versions in plan.recipes where pending.contains(versions[0].recipeID) {
            try store.writeRestoredRecipe(versions, receipt: receipt)
        }
    }

    /// Removes the recipes the receipt says were written, putting each removed one back on the receipt's list to
    /// write. Returns how many were kept because they have changed.
    static func undoRecipes(_ plan: JournalRestorePlan, in store: RecipeStore, receipt: String) throws -> Int {
        let written = Set(try store.recipeRestoreReceipt(receipt)?.written ?? [])
        var kept = 0
        for versions in plan.recipes where written.contains(versions[0].recipeID) {
            if try !store.removeRecipeIfUnchanged(versions, receipt: receipt) { kept += 1 }
        }
        return kept
    }

    /// The medication log a version 9 file carries, checked as a whole before anything is written. An id that is not a
    /// UUID or is listed twice, two medications with one name ignoring case, an unknown unit, a medication or dose that
    /// breaks a rule the store keeps, or a dose whose medication is not in the file refuses the whole file. A dose keeps
    /// its own unit: a dose logged before its medication's unit changed is in the old unit, and the app exports it so.
    private static func restoredMedications(
        _ items: [JournalExportMedication], doses: [JournalExportMedicationDose]
    ) throws -> (medications: [Medication], doses: [MedicationDose]) {
        var medicationIDs = Set<UUID>()
        var medicationNames = Set<String>()
        var medications: [Medication] = []
        for item in items {
            guard let id = UUID(uuidString: item.id), medicationIDs.insert(id).inserted,
                  let unit = MedicationUnit(rawValue: item.unit)
            else {
                throw JournalImportError.corrupt("the export lists a medication with an id that is not a UUID, twice, or a unit this build does not know")
            }
            // A device keeps one medication per name, so the app never writes two; a file that does would lose the
            // second medication's doses without a word.
            guard medicationNames.insert(item.name.lowercased()).inserted else {
                throw JournalImportError.corrupt("the export lists two medications named \(item.name)")
            }
            let medication = Medication(
                id: id, name: item.name, unit: unit, scheduleDays: item.scheduleDays, isArchived: item.isArchived)
            do { try medication.validate() } catch {
                throw JournalImportError.corrupt("the medication \(item.id) breaks a rule this build keeps")
            }
            medications.append(medication)
        }
        var doseIDs = Set<UUID>()
        var restoredDoses: [MedicationDose] = []
        for item in doses {
            guard let id = UUID(uuidString: item.id), doseIDs.insert(id).inserted,
                  let medicationID = UUID(uuidString: item.medicationID)
            else {
                throw JournalImportError.corrupt("the export lists a dose with an id that is not a UUID, or twice")
            }
            guard medicationIDs.contains(medicationID) else {
                throw JournalImportError.corrupt("the dose \(item.id) names a medication that is not in the export")
            }
            guard let unit = MedicationUnit(rawValue: item.unit) else {
                throw JournalImportError.corrupt("the dose \(item.id) has a unit this build does not know")
            }
            guard DecimalText.isValidDecimalText(item.amount), let amount = DecimalText.decode(item.amount) else {
                throw JournalImportError.corrupt("the dose \(item.id) has an amount this build cannot read")
            }
            let dose = MedicationDose(
                id: id, medicationID: medicationID, takenAt: item.takenAt, timeZoneIdentifier: item.timeZone,
                amount: amount, unit: unit, site: item.site, note: item.note)
            do { try dose.validate() } catch {
                throw JournalImportError.corrupt("the dose \(item.id) breaks a rule this build keeps")
            }
            restoredDoses.append(dose)
        }
        return (medications, restoredDoses)
    }

    /// The medications and doses a restore would add to this device: a file medication only when the device holds neither
    /// its identifier nor its name, and a dose only when the device holds no dose with its identifier and either the
    /// restore adds its medication or the device holds its medication under the file's name, ignoring case. A file
    /// medication whose identifier the device holds under another name is left out with its doses, as one whose name
    /// is taken is, so a dose never lands on a medication of another name. The dose keeps its own unit. Read now, so a
    /// resume sees the device as it is.
    static func plannedMedications(_ plan: JournalRestorePlan, in store: MedicationStore) throws -> MedicationRestoreSet {
        let stored = try store.medications()
        let storedIDs = Set(stored.map(\.id))
        let storedNames = Set(stored.map { $0.name.lowercased() })
        let medications = plan.medications.filter {
            !storedIDs.contains($0.id) && !storedNames.contains($0.name.lowercased())
        }
        let plannedIDs = Set(medications.map(\.id))
        let storedNameByID = Dictionary(stored.map { ($0.id, $0.name.lowercased()) }, uniquingKeysWith: { first, _ in first })
        let heldUnderFileName = Set(plan.medications.filter { storedNameByID[$0.id] == $0.name.lowercased() }.map(\.id))
        let storedDoseIDs = Set(try store.allDoses().map(\.id))
        let doses = plan.medicationDoses.filter { dose in
            !storedDoseIDs.contains(dose.id)
                && (plannedIDs.contains(dose.medicationID) || heldUnderFileName.contains(dose.medicationID))
        }
        return MedicationRestoreSet(medications: medications, doses: doses)
    }

    /// Whether the medication receipt is done, as `MedicationStore.medicationRestoreReceiptDone` reads it. A receipt this
    /// build cannot read is removed and reads as none, so the restore plans its rows again from the device, add-only by
    /// identifier and name, as a run that never reached the medications would. A row the stopped run wrote is then held
    /// and is not written again; a row the person deleted since that run can come back, which an unreadable receipt
    /// cannot prevent. Without this, the receipt would stop every later restore and undo of the file.
    static func medicationReceiptDone(_ digest: String, in store: MedicationStore) throws -> Bool? {
        do { return try store.medicationRestoreReceiptDone(digest) } catch MedicationStoreError.unreadableReceipt {
            try store.removeMedicationRestoreReceipt(digest)
            return nil
        }
    }

    /// The rows the medication receipt still names, with an unreadable receipt removed and read as none, as above. A
    /// receipt that is read keeps its ledger: the rows it still names are written under the store's own checks, which
    /// leave out a dose whose medication is now stored under another name than the file's.
    static func medicationReceipt(_ digest: String, in store: MedicationStore) throws -> MedicationRestoreSet? {
        do { return try store.medicationRestoreReceipt(digest) } catch MedicationStoreError.unreadableReceipt {
            try store.removeMedicationRestoreReceipt(digest)
            return nil
        }
    }

    /// Writes the planned rows, medications first and then doses, each with its receipt entry in one save. A row the device
    /// already holds is left as it is, and it leaves the receipt either way. A dose is written only while its medication
    /// is stored under the name `plan` gives it, checked by the store in the save that writes the dose, so a medication
    /// renamed on the device between two runs, or during this one, gets none of the file's doses.
    static func addMissingMedications(
        _ recorded: MedicationRestoreSet, names plan: JournalRestorePlan, into store: MedicationStore, receipt: String
    ) throws {
        let names = Dictionary(plan.medications.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for medication in recorded.medications {
            _ = try store.writeRestoredMedication(medication, receipt: receipt)
        }
        // Doses go in batches, each one save with its receipt entries, so the receipt is rewritten about twenty times
        // however long the log is, and never fewer than 250 doses go in one save.
        let batchSize = max(250, (recorded.doses.count + 19) / 20)
        var start = 0
        while start < recorded.doses.count {
            let end = min(start + batchSize, recorded.doses.count)
            _ = try store.writeRestoredDoses(Array(recorded.doses[start..<end]), medicationNames: names, receipt: receipt)
            start = end
        }
    }

    /// Removes the rows a restore wrote, but only where the device still holds exactly the row it wrote. Doses go first, so a
    /// medication is removed only once no dose of it is left. Each check and its removal happen in one store save, so a dose
    /// the person logs during the undo is never removed. A row the person has changed, and a medication that still holds a
    /// dose, are left alone and make the undo unclean. With a receipt, every row removed goes back to the receipt's rows
    /// to write in the same save, so a retry of the same file restores it. Returns false when a row was left or a removal
    /// failed.
    static func undoMedications(_ written: MedicationRestoreSet, in store: MedicationStore?, receipt: String? = nil) -> Bool {
        guard let store else { return true }
        var clean = true
        for dose in written.doses {
            do { if try !store.undoRestoredDose(dose, receipt: receipt) { clean = false } } catch { clean = false }
        }
        for medication in written.medications {
            do { if try !store.undoRestoredMedication(medication, receipt: receipt) { clean = false } } catch { clean = false }
        }
        return clean
    }

    /// The goals a version 8 file carries. A goal the file lists twice, or one with a name, target or unit this
    /// build cannot read, refuses the whole file.
    private static func restoredGoals(_ items: [JournalExportGoal]) throws -> [NutrientGoal] {
        var seen = Set<String>()
        return try items.map { item in
            // The "restore-receipt:" prefix is the goal table's own receipt rows, so a goal can never use it.
            guard !item.nutrient.isEmpty, item.nutrient.unicodeScalars.count <= 64, !item.nutrient.hasPrefix("restore-receipt:"),
                  seen.insert(item.nutrient).inserted
            else {
                throw JournalImportError.corrupt("the export lists a goal with no name or more than once")
            }
            guard DecimalText.isValidDecimalText(item.target), let target = DecimalText.decode(item.target),
                  let unit = try? MeasureUnit(symbol: item.unit)
            else {
                throw JournalImportError.corrupt("the goal \(item.nutrient) has a target or unit this build cannot read")
            }
            let goal = NutrientGoal(nutrient: item.nutrient, target: target, unit: unit)
            try goal.validate()
            return goal
        }
    }

    /// Removes the goals a restore recorded, but only where the device still holds exactly the value it set. A
    /// goal the person set or changed since is left alone, and a recorded nutrient with no goal is a no-op. Returns
    /// false when a removal failed, so the caller reports the restore as partial rather than clean.
    static func undoGoals(_ recorded: [NutrientGoal], in store: GoalStore?) -> Bool {
        guard let store else { return true }
        var clean = true
        for planned in recorded {
            // A goal that cannot be read may be one this run wrote, so it is left behind rather than taken as not ours.
            let current: NutrientGoal?
            do { current = try store.goal(for: planned.nutrient) } catch { clean = false; continue }
            // A goal the person has since changed is theirs now, so it stays. It is still a goal from the file that is left
            // behind, so the undo is not clean. A goal already gone needs nothing.
            guard let current else { continue }
            guard current == planned else { clean = false; continue }
            do { try store.removeGoal(nutrient: planned.nutrient) } catch { clean = false }
        }
        return clean
    }

    /// `added` is filled as it goes, so a failure part-way leaves the nutrients already set in it for an undo.
    /// What the journal still holds, read after a failed undo. Nil when it cannot be read: an unreadable journal is an
    /// unknown count, never zero.
    static func retainedCounts(in store: JournalStore) -> (intakes: Int, tombstones: Int)? {
        do {
            let intakes = try store.activeIntakes().count
            let tombstones = try (store as? JournalTombstoneSource)?.deletedIntakes().count ?? 0
            return (intakes, tombstones)
        } catch {
            return nil
        }
    }

    /// Each goal is written with its receipt entry in one save, so a goal the person deletes after its write is never
    /// added again by a resume, and a goal the person already holds is left as it is.
    static func addMissingGoals(_ goals: [NutrientGoal], into store: GoalStore, receipt: String) throws {
        for goal in goals {
            _ = try store.writeRestoredGoal(goal, receipt: receipt)
        }
    }

    /// The units a version 6 file carries, refused as a whole when one is not a unit this build knows.
    private static func restoredLoggedUnits(_ items: [JournalExportLoggedUnit]) throws -> [JournalLoggedUnit] {
        var seen = Set<String>()
        return try items.map { item in
            guard JournalImportV6Keys.loggedUnitSymbols.contains(item.unit), !item.intakeID.isEmpty,
                !item.componentID.isEmpty, let unit = try? MeasureUnit(symbol: item.unit),
                seen.insert(item.intakeID + "\u{1F}" + item.componentID).inserted
            else {
                throw JournalImportError.malformed(
                    "$.logged_units: \(item.unit) is not one of tsp, tbsp, cup or fl oz, an id is empty, or a component is listed twice")
            }
            return JournalLoggedUnit(intakeID: item.intakeID, componentID: item.componentID, unit: unit)
        }
    }

    /// The saved meals a version 4 file carries, refused as a whole when any breaks a rule the app keeps when
    /// it saves one (`JournalSavedMealLimits`): a restore must never write a list the app would refuse to save.
    private static func restoredSavedMeals(
        _ exported: [JournalExportSavedMeal], products: [String: ProductDefinition]
    ) throws -> [JournalSavedMeal] {
        guard exported.count <= JournalSavedMealLimits.maximumMeals else {
            throw JournalImportError.corrupt(
                "the export lists \(exported.count) saved meals, more than \(JournalSavedMealLimits.maximumMeals)")
        }
        var ids = Set<String>()
        var names: [String] = []
        var meals: [JournalSavedMeal] = []
        for savedMeal in exported {
            guard ids.insert(savedMeal.id).inserted else {
                throw JournalImportError.corrupt("the export lists the saved meal \(savedMeal.id) twice")
            }
            let name = JournalSavedMealLimits.trimmedName(savedMeal.name)
            guard !name.isEmpty, name.count <= JournalSavedMealLimits.maximumNameLength else {
                throw JournalImportError.corrupt("the saved meal \(savedMeal.id) has a name the app cannot keep")
            }
            guard !names.contains(where: { JournalSavedMealLimits.sameName($0, name) }) else {
                throw JournalImportError.corrupt("the saved meal \(savedMeal.id) repeats another saved meal's name")
            }
            names.append(name)
            var meal: MealLabel?
            if let raw = savedMeal.meal {
                guard let label = MealLabel(rawValue: raw) else {
                    throw JournalImportError.corrupt("the saved meal \(savedMeal.id) names the meal \(raw)")
                }
                meal = label
            }
            guard (1...JournalSavedMealLimits.maximumItems).contains(savedMeal.items.count) else {
                throw JournalImportError.corrupt(
                    "the saved meal \(savedMeal.id) has \(savedMeal.items.count) items, not 1 to "
                        + "\(JournalSavedMealLimits.maximumItems)")
            }
            var itemIDs = Set<String>()
            var items: [FavoriteTemplate] = []
            for item in savedMeal.items {
                let label = "the saved meal \(savedMeal.id) item \(item.id)"
                guard itemIDs.insert(item.id).inserted else { throw JournalImportError.corrupt("\(label) is listed twice") }
                // The group's meal applies to every item, so an item that names one of its own is not what the
                // app writes and is refused rather than silently changed.
                guard item.meal == nil else { throw JournalImportError.corrupt("\(label) names a meal of its own") }
                // An item with no amounts is one the app never saves, and logging it would add nothing.
                guard !item.components.isEmpty else { throw JournalImportError.corrupt("\(label) has no components") }
                items.append(try restoredTemplate(item, named: label, products: products))
            }
            meals.append(JournalSavedMeal(id: savedMeal.id, name: name, meal: meal, items: items))
        }
        return meals
    }

    /// A favorite, or a saved meal's item, as the template the app keeps. `named` says which, in a refusal.
    private static func restoredTemplate(
        _ template: JournalExportFavorite, named label: String, products: [String: ProductDefinition]
    ) throws -> FavoriteTemplate {
        var restoredComponents: [FavoriteComponent] = []
        var componentIDs = Set<String>()
        for component in template.components {
            guard JournalValidation.isValidComponentID(component.componentID) else {
                throw JournalImportError.corrupt("\(label) has the component id \(component.componentID)")
            }
            guard componentIDs.insert(component.componentID).inserted else {
                throw JournalImportError.corrupt("\(label) names \(component.componentID) twice")
            }
            guard component.valueState == .known, let text = component.amount,
                  DecimalText.isValidDecimalText(text), let amount = DecimalText.decode(text)
            else {
                throw JournalImportError.corrupt("\(label) has no exact decimal amount for \(component.componentID)")
            }
            // A template is something to repeat, so every component has to name a quantity. Zero and
            // negative amounts are refused rather than stored: repeating one asks the person to eat
            // nothing, or to subtract something from a meal, and neither is a template that can be shown
            // as amounts or turned into an intake.
            guard amount > 0 else {
                throw JournalImportError.corrupt(
                    "\(label) has the amount \(text) for \(component.componentID), which is not a quantity")
            }
            // The stores keep a unit symbol as text and never parse it, so an unusable symbol would be stored
            // happily and only fail later, when the person repeats the template and the amounts come back
            // empty. A template that cannot be repeated is not worth restoring.
            guard (try? MeasureUnit(symbol: component.unit)) != nil else {
                throw JournalImportError.corrupt(
                    "\(label) uses the unit \(component.unit), which this build does not know")
            }
            // The share is read back as it was exported, and must be a percentage; an old export has none.
            var share: String?
            if let shareText = component.hydrationPercent {
                guard DecimalText.isValidDecimalText(shareText), let value = DecimalText.decode(shareText), value >= 0, value <= 100 else {
                    throw JournalImportError.corrupt(
                        "\(label) has the water share \(shareText), which is not a percentage from 0 to 100")
                }
                share = DecimalText.encode(value)
            }
            restoredComponents.append(
                FavoriteComponent(
                    componentID: component.componentID, name: component.name, amountText: text,
                    unitSymbol: component.unit, hydrationPercentText: share))
        }
        if let snapshotID = template.productSnapshotID, products[snapshotID] == nil {
            throw JournalImportError.corrupt(
                "\(label) uses the product snapshot \(snapshotID), which the export does not define")
        }
        return FavoriteTemplate(
            id: template.id, displayName: template.displayName, category: template.category,
            components: restoredComponents, productSnapshotID: template.productSnapshotID, meal: template.meal)
    }

    /// The time zone an entry was recorded in. It is what says when an entry happened where the person was,
    /// so it has to be a name a calendar can actually resolve: an empty string, or one nothing knows, would
    /// be stored as text and read back as a zone the app cannot use, and there would be nothing to repair it
    /// from later. A name the relay encoder refuses (host-local keys such as `localtime`, the `posix/` and
    /// `right/` copies of the database) is refused here too, so an entry never imports only to fail delivery.
    private static func checkTimeZone(_ identifier: String, of intakeID: String) throws {
        guard !identifier.isEmpty, IntakeContextTimestamp.portableZone(identifier: identifier) != nil else {
            throw JournalImportError.corrupt(
                "\(intakeID) has the time zone \"\(identifier)\", which is not a time zone name this app can use")
        }
    }

    private static func productIndex(
        _ provenance: [JournalExportProvenance]
    ) throws -> [String: ProductDefinition] {
        var productsByID: [String: ProductDefinition] = [:]
        for item in provenance {
            try merge(ProductDefinition(provenance: item), into: &productsByID)
        }
        return productsByID
    }

    /// Adds a snapshot to the index. The same id twice is fine when both copies say the same thing, which
    /// is what a revision's own provenance and the products list always are in a file this app wrote; two
    /// different products under one id is a corrupt file.
    private static func merge(
        _ product: ProductDefinition, into productsByID: inout [String: ProductDefinition]
    ) throws {
        guard let existing = productsByID[product.snapshotID] else {
            productsByID[product.snapshotID] = product
            return
        }
        guard existing == product else {
            throw JournalImportError.corrupt(
                "the export gives the product snapshot \(product.snapshotID) two different definitions")
        }
    }

    /// The components of one revision, with exact decimal amounts.
    private static func components(
        of revision: JournalExportRevision, in intakeID: String
    ) throws -> [IntakeComponent] {
        var seen = Set<String>()
        var components: [IntakeComponent] = []
        for component in revision.components {
            guard JournalValidation.isValidComponentID(component.componentID) else {
                throw JournalImportError.corrupt(
                    "revision \(revision.number) of \(intakeID) has the component id \(component.componentID)")
            }
            guard seen.insert(component.componentID).inserted else {
                throw JournalImportError.corrupt(
                    "revision \(revision.number) of \(intakeID) names \(component.componentID) twice")
            }
            guard let unit = try? MeasureUnit(symbol: component.unit) else {
                throw JournalImportError.corrupt(
                    "revision \(revision.number) of \(intakeID) uses the unit \(component.unit), "
                        + "which this build does not know")
            }
            switch component.valueState {
            case .known:
                guard let text = component.amount, DecimalText.isValidDecimalText(text),
                      let amount = DecimalText.decode(text) else {
                    throw JournalImportError.corrupt(
                        "revision \(revision.number) of \(intakeID) has an amount for "
                            + "\(component.componentID) that is not exact decimal text")
                }
                // A component amount is a measured quantity, so zero is allowed but a negative one is not. The
                // journal would store it, and every later delivery of the intake would then fail, so the file is
                // refused before anything is written.
                guard amount >= 0 else {
                    throw JournalImportError.corrupt(
                        "revision \(revision.number) of \(intakeID) has the amount \(text) for "
                            + "\(component.componentID), which is negative and not a quantity")
                }
                var hydration: Decimal?
                if let text = component.hydrationPercent {
                    guard DecimalText.isValidDecimalText(text), let share = DecimalText.decode(text), share >= 0, share <= 100 else {
                        throw JournalImportError.corrupt(
                            "revision \(revision.number) of \(intakeID) has the water share \(text) for "
                                + "\(component.componentID), which is not a percentage from 0 to 100")
                    }
                    hydration = share
                }
                components.append(
                    IntakeComponent(
                        componentID: component.componentID, name: component.name, amount: amount, unit: unit,
                        hydrationPercent: hydration))
            case .unknown:
                // The journal keeps a missing amount as a not-a-number decimal and refuses to write one,
                // so a revision that carries a missing amount cannot be stored. Restoring it as 0 would
                // turn "not known" into "none", which is the one thing the contract never allows, so the
                // file is refused and the journal is left alone.
                throw JournalImportError.corrupt(
                    "revision \(revision.number) of \(intakeID) has no amount for "
                        + "\(component.componentID), which this journal cannot store")
            }
        }
        return components
    }
}
