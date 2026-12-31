import Foundation
import NutritionDomain
import SwiftData

@Model
final class RecipeVersionRecord {
    var recipeID: String
    var number: Int
    var title: String
    var notes: String
    /// JSON of the ingredients and yield; every decimal is POSIX text.
    var payloadJSON: String
    var createdAt: Date

    init(recipeID: String, number: Int, title: String, notes: String, payloadJSON: String, createdAt: Date) {
        self.recipeID = recipeID
        self.number = number
        self.title = title
        self.notes = notes
        self.payloadJSON = payloadJSON
        self.createdAt = createdAt
    }
}

@Model
final class RecipeTombstoneRecord {
    var recipeID: String
    var deletedAt: Date

    init(recipeID: String, deletedAt: Date) {
        self.recipeID = recipeID
        self.deletedAt = deletedAt
    }
}

private struct NutrientDTO: Codable {
    var id: String
    /// "known", "unknown", "notApplicable" or "belowThreshold".
    var state: String
    var valueText: String?
    var unitSymbol: String?
}

private struct IngredientDTO: Codable {
    var id: String
    var name: String
    var amountText: String
    var unitSymbol: String
    var basisSymbol: String?
    var densityText: String?
    var sourceNote: String?
    var nutrients: [NutrientDTO]
}

private struct YieldDTO: Codable {
    /// "servings" or "total".
    var kind: String
    var amountText: String
    var unitSymbol: String?
}

private struct PayloadDTO: Codable {
    var ingredients: [IngredientDTO]
    var yield: YieldDTO
}

/// Recipes in their own store file; the URL is injected. Nothing here is shared or synced.
public final class SwiftDataRecipeStore: RecipeStore, JournalErasing, @unchecked Sendable {
    private let lock = NSLock()
    /// Held across each whole write so two saves never read the same latest number.
    private let writeLock = NSLock()
    private var container: ModelContainer?

    private let storeURL: URL
    private let fileOperations: StoreFileOperations
    /// True after an erase whose reopen failed; the next call tries the reopen again.
    private var reopenPending = false
    /// True once `close()` has run. Closing is final: an erase in flight when it runs must not reopen the store (#1156).
    private var closeRequested = false

    public convenience init(url: URL) throws {
        try self.init(url: url, fileOperations: .systemOperations(opening: Self.makeContainer))
    }

    /// The store at `url`, with the file steps an erase takes, so a test can make each one fail.
    init(url: URL, fileOperations: StoreFileOperations) throws {
        storeURL = url
        self.fileOperations = fileOperations
        container = try fileOperations.openContainer(url)
    }

    static func makeContainer(url: URL) throws -> ModelContainer {
        let schema = Schema([RecipeVersionRecord.self, RecipeTombstoneRecord.self])
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: configuration)
    }

    public func close() {
        lock.withLock {
            container = nil
            reopenPending = false
            closeRequested = true
        }
    }

    private func openContainer() throws -> ModelContainer {
        try lock.withLock {
            if container == nil, reopenPending {
                container = try fileOperations.openContainer(storeURL)
                reopenPending = false
            }
            guard let container else { throw RecipeStoreError.closed }
            return container
        }
    }

    public func saveNewVersion(_ version: RecipeVersion) throws {
        try version.validate()
        guard !version.recipeID.hasPrefix(Self.receiptPrefix) else {
            throw RecipeStoreError.corruptRecord("reserved recipe id")
        }
        let payload = try Self.encodePayload(version)
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        let id = version.recipeID
        let tombstones = try context.fetch(FetchDescriptor<RecipeTombstoneRecord>(
            predicate: #Predicate<RecipeTombstoneRecord> { $0.recipeID == id }))
        guard tombstones.isEmpty else { throw RecipeStoreError.recipeDeleted(id) }
        let rows = try context.fetch(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == id }))
        let latest = rows.map { $0.number }.max() ?? 0
        guard version.number == latest + 1 else {
            throw RecipeStoreError.versionConflict(expected: latest + 1, got: version.number)
        }
        context.insert(RecipeVersionRecord(
            recipeID: id, number: version.number, title: version.title, notes: version.notes,
            payloadJSON: payload, createdAt: version.createdAt))
        try context.save()
    }

    /// Every stored version is decoded, not only the newest one of each recipe: a row that cannot be
    /// read is skipped and counted wherever it sits in a recipe's history, because editing a recipe
    /// reads every version. The recipe stays visible on its newest version that can be read.
    public func list() throws -> RecipeListResult {
        let context = ModelContext(try openContainer())
        let tombstones = try context.fetch(FetchDescriptor<RecipeTombstoneRecord>())
        let hidden = Set(tombstones.map { $0.recipeID })
        let rows = try context.fetch(FetchDescriptor<RecipeVersionRecord>())
        var latestByRecipe: [String: RecipeVersion] = [:]
        var skipped = 0
        for row in rows where !hidden.contains(row.recipeID) && !row.recipeID.hasPrefix(Self.receiptPrefix) {
            guard let decoded = try? Self.decode(row) else {
                skipped += 1
                continue
            }
            if let current = latestByRecipe[decoded.recipeID], current.number >= decoded.number { continue }
            latestByRecipe[decoded.recipeID] = decoded
        }
        var recipes = Array(latestByRecipe.values)
        recipes.sort {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.recipeID < $1.recipeID
        }
        return RecipeListResult(recipes: recipes, skippedCount: skipped)
    }

    public func version(recipeID: String, number: Int) throws -> RecipeVersion? {
        guard !recipeID.hasPrefix(Self.receiptPrefix) else { return nil }
        let context = ModelContext(try openContainer())
        let rows = try context.fetch(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == recipeID && $0.number == number }))
        guard let row = rows.first else { return nil }
        return try Self.decode(row)
    }

    /// Every readable version, oldest first. A row that cannot be decoded is skipped like everywhere
    /// else, so one damaged version in a recipe's history does not stop the next one from being
    /// written; `list()` counts the rows it skips.
    public func versions(of recipeID: String) throws -> [RecipeVersion] {
        guard !recipeID.hasPrefix(Self.receiptPrefix) else { return [] }
        let context = ModelContext(try openContainer())
        let rows = try context.fetch(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == recipeID },
            sortBy: [SortDescriptor(\.number)]))
        return rows.compactMap { try? Self.decode($0) }
    }

    public func deleteRecipe(id: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        let existing = try context.fetch(FetchDescriptor<RecipeTombstoneRecord>(
            predicate: #Predicate<RecipeTombstoneRecord> { $0.recipeID == id }))
        guard existing.isEmpty else { return }
        context.insert(RecipeTombstoneRecord(recipeID: id, deletedAt: Date()))
        try context.save()
    }

    // MARK: Restoring an import

    /// A restore receipt is a row of the version table under an id no recipe can have, so it is written in the same
    /// store and erased with the recipes, and `list()` skips it. Its `payloadJSON` holds the receipt.
    private static let receiptPrefix = "restore-receipt:"

    public func hasRecipe(id: String) throws -> Bool {
        let context = ModelContext(try openContainer())
        let versions = try context.fetchCount(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == id }))
        let tombstones = try context.fetchCount(FetchDescriptor<RecipeTombstoneRecord>(
            predicate: #Predicate<RecipeTombstoneRecord> { $0.recipeID == id }))
        return versions + tombstones > 0
    }

    public func recordRecipeRestoreReceipt(_ receipt: String, recipeIDs: [String]) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        let payload = try Self.encodeReceipt(RecipeRestoreReceipt(pending: recipeIDs))
        if let row = try receiptRow(receipt, in: context) {
            row.payloadJSON = payload
        } else {
            context.insert(RecipeVersionRecord(
                recipeID: Self.receiptPrefix + receipt, number: 0, title: "", notes: "", payloadJSON: payload,
                createdAt: Date()))
        }
        try context.save()
    }

    public func recipeRestoreReceipt(_ receipt: String) throws -> RecipeRestoreReceipt? {
        let context = ModelContext(try openContainer())
        return try receiptRow(receipt, in: context).map { try Self.decodeReceipt($0) }
    }

    @discardableResult
    public func writeRestoredRecipe(_ versions: [RecipeVersion], receipt: String) throws -> Bool {
        guard let id = versions.first?.recipeID, !id.hasPrefix(Self.receiptPrefix),
              versions.allSatisfy({ $0.recipeID == id })
        else { throw JournalImportError.corrupt("a restored recipe has no versions of one recipe") }
        let payloads = try versions.map { version -> String in
            try version.validate()
            return try Self.encodePayload(version)
        }
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        guard let row = try receiptRow(receipt, in: context) else {
            throw JournalImportError.corrupt("the recipe restore receipt is missing")
        }
        var record = try Self.decodeReceipt(row)
        let known = try hasRecipe(id: id)
        if !known {
            for (version, payload) in zip(versions, payloads) {
                context.insert(RecipeVersionRecord(
                    recipeID: id, number: version.number, title: version.title, notes: version.notes,
                    payloadJSON: payload, createdAt: version.createdAt))
            }
            record.written.append(id)
        }
        record.pending.removeAll { $0 == id }
        row.payloadJSON = try Self.encodeReceipt(record)
        try context.save()
        return !known
    }

    public func markRecipeRestoreReceiptDone(_ receipt: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        guard let row = try receiptRow(receipt, in: context) else {
            throw JournalImportError.corrupt("the recipe restore receipt is missing")
        }
        var record = try Self.decodeReceipt(row)
        guard record.pending.isEmpty else {
            throw JournalImportError.corrupt("the recipe restore receipt still lists recipes to write")
        }
        record.done = true
        row.payloadJSON = try Self.encodeReceipt(record)
        try context.save()
    }

    public func removeRecipeRestoreReceipt(_ receipt: String) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        guard let row = try receiptRow(receipt, in: context) else { return }
        context.delete(row)
        try context.save()
    }

    private func receiptRow(_ receipt: String, in context: ModelContext) throws -> RecipeVersionRecord? {
        let id = Self.receiptPrefix + receipt
        return try context.fetch(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == id })).first
    }

    private static func encodeReceipt(_ receipt: RecipeRestoreReceipt) throws -> String {
        String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
    }

    private static func decodeReceipt(_ row: RecipeVersionRecord) throws -> RecipeRestoreReceipt {
        guard let receipt = try? JSONDecoder().decode(RecipeRestoreReceipt.self, from: Data(row.payloadJSON.utf8))
        else { throw JournalImportError.corrupt("the recipe restore receipt cannot be read") }
        return receipt
    }

    // MARK: Undoing an import

    /// Removes a recipe an import added, rows and all, so a re-import does not meet a tombstone (#746). It removes
    /// only when the stored recipe is still exactly `versions`: a recipe with a new, changed or unreadable version,
    /// or one the person has deleted since, is left as it is. Returns whether it was removed.
    @discardableResult
    public func removeRecipeIfUnchanged(_ versions: [RecipeVersion], receipt: String? = nil) throws -> Bool {
        guard let id = versions.first?.recipeID, versions.allSatisfy({ $0.recipeID == id }) else { return false }
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        let tombstones = try context.fetch(FetchDescriptor<RecipeTombstoneRecord>(
            predicate: #Predicate<RecipeTombstoneRecord> { $0.recipeID == id }))
        let rows = try context.fetch(FetchDescriptor<RecipeVersionRecord>(
            predicate: #Predicate<RecipeVersionRecord> { $0.recipeID == id },
            sortBy: [SortDescriptor(\.number)]))
        guard tombstones.isEmpty, rows.count == versions.count,
              rows.compactMap({ try? Self.decode($0) }) == versions.sorted(by: { $0.number < $1.number })
        else { return false }
        for row in rows { context.delete(row) }
        if let receipt, let row = try receiptRow(receipt, in: context) {
            var record = try Self.decodeReceipt(row)
            record.written.removeAll { $0 == id }
            if !record.pending.contains(id) { record.pending.append(id) }
            record.done = false
            row.payloadJSON = try Self.encodeReceipt(record)
        }
        try context.save()
        return true
    }

    // MARK: Erasing

    public var erasureName: String { "recipes" }

    /// Removes every recipe version and every tombstone. Both are personal data: a version
    /// is the recipe as typed, and a tombstone names a recipe the person deleted, which is still their
    /// business and is never sent anywhere.
    ///
    /// The fetched rows are deleted one at a time rather than with the batch delete, which runs against
    /// the persistent store immediately and so cannot be rolled back with the save. The store stays
    /// open, and with the tombstones gone a recipe id can start again at version one. A closed store
    /// throws `RecipeStoreError.closed`.
    public func eraseAll() throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        do {
            let context = ModelContext(try openContainer())
            for row in try context.fetch(FetchDescriptor<RecipeTombstoneRecord>()) { context.delete(row) }
            for row in try context.fetch(FetchDescriptor<RecipeVersionRecord>()) { context.delete(row) }
            try context.save()
        }
        fileOperations.afterRowsDeleted()
        // The rows are gone from every read, but the store file keeps their bytes until SQLite reuses the pages, so
        // the file is replaced too, as the journal store's erase does (#228).
        try replaceFiles()
    }

    /// Replaces the store file with an empty one. The caller holds writeLock, so no write lands between the row delete
    /// and the file removal. A failed step is thrown; a failed reopen is retried by the next call.
    private func replaceFiles() throws {
        try lock.withLock {
            container = nil
            if closeRequested {
                // Closed during the erase: remove the files and reopen nothing, so no file is left behind and the store
                // holds no container (#1156).
                reopenPending = false
                if let error = fileOperations.removeStoreFiles(at: storeURL) { throw error }
                return
            }
            let result = fileOperations.replaceStoreFiles(at: storeURL)
            container = result.container
            reopenPending = result.container == nil
            if let error = result.error { throw error }
        }
    }

    /// Writes a row as given, bypassing validation, so tests can hold stored data the app would never write.
    func insertRawRowForTesting(recipeID: String, number: Int, title: String, payloadJSON: String, createdAt: Date) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let context = ModelContext(try openContainer())
        context.insert(RecipeVersionRecord(
            recipeID: recipeID, number: number, title: title, notes: "", payloadJSON: payloadJSON, createdAt: createdAt))
        try context.save()
    }

    // MARK: Encoding

    private static func encodePayload(_ version: RecipeVersion) throws -> String {
        let ingredients = version.ingredients.map { ingredient -> IngredientDTO in
            let nutrients = ingredient.perUnit.keys.sorted().map { key -> NutrientDTO in
                switch ingredient.perUnit[key] ?? .unknown {
                case .known(let amount, let unit):
                    return NutrientDTO(id: key, state: "known", valueText: DecimalText.encode(amount), unitSymbol: unit.symbol)
                case .unknown:
                    return NutrientDTO(id: key, state: "unknown", valueText: nil, unitSymbol: nil)
                case .notApplicable:
                    return NutrientDTO(id: key, state: "notApplicable", valueText: nil, unitSymbol: nil)
                case .belowReportingThreshold(let unit):
                    return NutrientDTO(id: key, state: "belowThreshold", valueText: nil, unitSymbol: unit?.symbol)
                }
            }
            return IngredientDTO(
                id: ingredient.id, name: ingredient.name,
                amountText: DecimalText.encode(ingredient.quantity.value), unitSymbol: ingredient.quantity.unit.symbol,
                basisSymbol: ingredient.basisUnit?.symbol,
                densityText: ingredient.density.map { DecimalText.encode($0) },
                sourceNote: ingredient.sourceNote, nutrients: nutrients)
        }
        let yieldDTO: YieldDTO
        switch version.yield {
        case .servings(let count):
            yieldDTO = YieldDTO(kind: "servings", amountText: DecimalText.encode(count), unitSymbol: nil)
        case .total(let quantity):
            yieldDTO = YieldDTO(kind: "total", amountText: DecimalText.encode(quantity.value), unitSymbol: quantity.unit.symbol)
        }
        let data = try JSONEncoder().encode(PayloadDTO(ingredients: ingredients, yield: yieldDTO))
        return String(decoding: data, as: UTF8.self)
    }

    private static func decode(_ row: RecipeVersionRecord) throws -> RecipeVersion {
        let corrupt = RecipeStoreError.corruptRecord("\(row.recipeID):\(row.number)")
        guard let payload = try? JSONDecoder().decode(PayloadDTO.self, from: Data(row.payloadJSON.utf8)) else {
            throw corrupt
        }
        var ingredients: [RecipeIngredient] = []
        for item in payload.ingredients {
            guard let amount = DecimalText.decode(item.amountText),
                let unit = try? UnitRegistry.unit(for: item.unitSymbol)
            else { throw corrupt }
            var basis: MeasureUnit?
            if let symbol = item.basisSymbol {
                guard let found = try? UnitRegistry.unit(for: symbol) else { throw corrupt }
                basis = found
            }
            var density: Decimal?
            if let text = item.densityText {
                guard let parsed = DecimalText.decode(text) else { throw corrupt }
                density = parsed
            }
            var perUnit: [String: NutrientValue] = [:]
            for nutrient in item.nutrients {
                switch nutrient.state {
                case "known":
                    guard let text = nutrient.valueText, let value = DecimalText.decode(text),
                        let symbol = nutrient.unitSymbol, let nutrientUnit = try? UnitRegistry.unit(for: symbol)
                    else { throw corrupt }
                    perUnit[nutrient.id] = .known(value, nutrientUnit)
                case "unknown":
                    perUnit[nutrient.id] = .unknown
                case "notApplicable":
                    perUnit[nutrient.id] = .notApplicable
                case "belowThreshold":
                    if let symbol = nutrient.unitSymbol {
                        guard let nutrientUnit = try? UnitRegistry.unit(for: symbol) else { throw corrupt }
                        perUnit[nutrient.id] = .belowReportingThreshold(nutrientUnit)
                    } else {
                        perUnit[nutrient.id] = .belowReportingThreshold(nil)
                    }
                default:
                    throw corrupt
                }
            }
            ingredients.append(RecipeIngredient(
                id: item.id, name: item.name, quantity: Quantity(value: amount, unit: unit), perUnit: perUnit,
                density: density, sourceNote: item.sourceNote, basisUnit: basis))
        }
        guard let yieldAmount = DecimalText.decode(payload.yield.amountText) else { throw corrupt }
        let yieldValue: RecipeYield
        switch payload.yield.kind {
        case "servings":
            yieldValue = .servings(yieldAmount)
        case "total":
            guard let symbol = payload.yield.unitSymbol, let unit = try? UnitRegistry.unit(for: symbol) else { throw corrupt }
            yieldValue = .total(Quantity(value: yieldAmount, unit: unit))
        default:
            throw corrupt
        }
        let version = RecipeVersion(
            recipeID: row.recipeID, number: row.number, title: row.title, ingredients: ingredients,
            yield: yieldValue, notes: row.notes, createdAt: row.createdAt)
        do {
            try version.validate()
        } catch {
            throw corrupt
        }
        return version
    }
}
