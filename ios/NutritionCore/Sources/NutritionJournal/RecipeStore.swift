import Foundation

public enum RecipeStoreError: Error, Sendable, Equatable {
    case closed
    case versionConflict(expected: Int, got: Int)
    case recipeDeleted(String)
    case corruptRecord(String)
}

public struct RecipeListResult: Sendable, Equatable {
    /// The latest version of each recipe that is not deleted, newest first.
    public let recipes: [RecipeVersion]
    /// Stored rows that could not be read or failed validation.
    public let skippedCount: Int

    public init(recipes: [RecipeVersion], skippedCount: Int) {
        self.recipes = recipes
        self.skippedCount = skippedCount
    }
}

/// What one restore recorded about the recipes it adds: the ids still to write and the ids it wrote.
public struct RecipeRestoreReceipt: Sendable, Hashable, Codable {
    public var pending: [String]
    public var written: [String]
    public var done: Bool

    public init(pending: [String], written: [String] = [], done: Bool = false) {
        self.pending = pending
        self.written = written
        self.done = done
    }
}

public protocol RecipeStore: AnyObject, Sendable {
    /// The version number must be 1 for a new recipe, else the latest number plus one. Never overwrites.
    func saveNewVersion(_ version: RecipeVersion) throws
    func list() throws -> RecipeListResult
    func version(recipeID: String, number: Int) throws -> RecipeVersion?
    /// Every readable version, oldest first. Still available after the recipe is deleted; a stored
    /// row that cannot be read is skipped and counted by `list()`.
    func versions(of recipeID: String) throws -> [RecipeVersion]
    /// Hides the recipe from `list()`. Every stored version is kept.
    func deleteRecipe(id: String) throws
    func close()
    /// Whether the store knows this recipe at all: any stored version, readable or not, or a deletion of it.
    func hasRecipe(id: String) throws -> Bool
    /// Records the recipes a restore is about to add, before any of them is written.
    func recordRecipeRestoreReceipt(_ receipt: String, recipeIDs: [String]) throws
    /// Nil when there is no receipt. Throws when there is one that cannot be read.
    func recipeRestoreReceipt(_ receipt: String) throws -> RecipeRestoreReceipt?
    /// Writes every version of one restored recipe and moves its id to written, in one save. Returns false, writing
    /// no version, when the store already knows the recipe; the id leaves the pending list either way.
    @discardableResult
    func writeRestoredRecipe(_ versions: [RecipeVersion], receipt: String) throws -> Bool
    /// Refused while the receipt still lists a recipe to write.
    func markRecipeRestoreReceiptDone(_ receipt: String) throws
    /// A receipt that is not there is not an error.
    func removeRecipeRestoreReceipt(_ receipt: String) throws
    /// Removes a restored recipe, rows and all, only while it is still exactly `versions`. With a receipt, the same
    /// save moves the id back to the recipes to write, so a retry of the file restores it.
    @discardableResult
    func removeRecipeIfUnchanged(_ versions: [RecipeVersion], receipt: String?) throws -> Bool
}

/// A store that keeps no receipts refuses a recipe restore, so a recipe is never written without the record that
/// undo would need.
extension RecipeStore {
    /// A store that cannot see deletions says it knows every id, so a restore never brings a deleted recipe back.
    public func hasRecipe(id: String) throws -> Bool { true }
    public func recordRecipeRestoreReceipt(_ receipt: String, recipeIDs: [String]) throws {
        throw JournalImportError.corrupt("this recipe store keeps no restore receipt")
    }
    public func recipeRestoreReceipt(_ receipt: String) throws -> RecipeRestoreReceipt? { nil }
    public func writeRestoredRecipe(_ versions: [RecipeVersion], receipt: String) throws -> Bool {
        throw JournalImportError.corrupt("this recipe store keeps no restore receipt")
    }
    public func markRecipeRestoreReceiptDone(_ receipt: String) throws {
        throw JournalImportError.corrupt("this recipe store keeps no restore receipt")
    }
    public func removeRecipeRestoreReceipt(_ receipt: String) throws {}
    public func removeRecipeIfUnchanged(_ versions: [RecipeVersion], receipt: String?) throws -> Bool { false }
}
