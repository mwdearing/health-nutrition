import Foundation
import NutritionDomain

/// One recipe in the journal export (#746): every stored version, oldest first. Amounts are exact decimal text.
/// Nothing writes these into a document yet; the schema version that carries them comes with the restore.
public struct JournalExportRecipe: Sendable, Hashable, Codable {
    public var recipeID: String
    public var versions: [JournalExportRecipeVersion]

    enum CodingKeys: String, CodingKey {
        case recipeID = "recipe_id"
        case versions
    }

    public init(versions: [RecipeVersion]) {
        recipeID = versions.first?.recipeID ?? ""
        self.versions = versions.sorted { $0.number < $1.number }.map(JournalExportRecipeVersion.init)
    }

    /// The versions as the recipe store holds them. Throws when a value cannot be read or breaks a recipe rule.
    public func recipeVersions() throws -> [RecipeVersion] {
        try versions.map { try $0.recipeVersion(recipeID: recipeID) }
    }
}

public struct JournalExportRecipeVersion: Sendable, Hashable, Codable {
    public var number: Int
    public var title: String
    public var notes: String
    public var createdAt: Date
    public var yield: JournalExportRecipeYield
    public var ingredients: [JournalExportRecipeIngredient]

    enum CodingKeys: String, CodingKey {
        case number, title, notes
        case createdAt = "created_at"
        case yield, ingredients
    }

    init(_ version: RecipeVersion) {
        number = version.number
        title = version.title
        notes = version.notes
        createdAt = version.createdAt
        yield = JournalExportRecipeYield(version.yield)
        ingredients = version.ingredients.map(JournalExportRecipeIngredient.init)
    }

    func recipeVersion(recipeID: String) throws -> RecipeVersion {
        let version = RecipeVersion(
            recipeID: recipeID, number: number, title: title,
            ingredients: try ingredients.map { try $0.ingredient() }, yield: try yield.recipeYield(),
            notes: notes, createdAt: createdAt)
        try version.validate()
        return version
    }
}

public struct JournalExportRecipeYield: Sendable, Hashable, Codable {
    /// "servings" or "total".
    public var kind: String
    public var amount: String
    /// Set only for a "total" yield; written as null otherwise.
    public var unit: String?

    init(_ yield: RecipeYield) {
        switch yield {
        case .servings(let count):
            (kind, amount, unit) = ("servings", DecimalText.encode(count), nil)
        case .total(let quantity):
            (kind, amount, unit) = ("total", DecimalText.encode(quantity.value), quantity.unit.symbol)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(amount, forKey: .amount)
        try encodeNullable(unit, forKey: .unit, in: &container)
    }

    func recipeYield() throws -> RecipeYield {
        let value = try exactDecimal(amount)
        switch (kind, unit) {
        case ("servings", nil):
            return .servings(value)
        case ("total", let symbol?):
            return .total(Quantity(value: value, unit: try UnitRegistry.unit(for: symbol)))
        default:
            throw JournalImportError.malformed("a recipe yield is servings with no unit, or a total with one")
        }
    }
}

public struct JournalExportRecipeIngredient: Sendable, Hashable, Codable {
    public var ingredientID: String
    public var name: String
    public var amount: String
    public var unit: String
    public var basisUnit: String?
    public var density: String?
    public var sourceNote: String?
    public var nutrients: [JournalExportRecipeNutrient]

    enum CodingKeys: String, CodingKey {
        case ingredientID = "ingredient_id"
        case name, amount, unit
        case basisUnit = "basis_unit"
        case density
        case sourceNote = "source_note"
        case nutrients
    }

    init(_ ingredient: RecipeIngredient) {
        ingredientID = ingredient.id
        name = ingredient.name
        amount = DecimalText.encode(ingredient.quantity.value)
        unit = ingredient.quantity.unit.symbol
        basisUnit = ingredient.basisUnit?.symbol
        density = ingredient.density.map(DecimalText.encode)
        sourceNote = ingredient.sourceNote
        nutrients = ingredient.perUnit.keys.sorted().map {
            JournalExportRecipeNutrient(nutrient: $0, value: ingredient.perUnit[$0] ?? .unknown)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ingredientID, forKey: .ingredientID)
        try container.encode(name, forKey: .name)
        try container.encode(amount, forKey: .amount)
        try container.encode(unit, forKey: .unit)
        try encodeNullable(basisUnit, forKey: .basisUnit, in: &container)
        try encodeNullable(density, forKey: .density, in: &container)
        try encodeNullable(sourceNote, forKey: .sourceNote, in: &container)
        try container.encode(nutrients, forKey: .nutrients)
    }

    func ingredient() throws -> RecipeIngredient {
        var perUnit: [String: NutrientValue] = [:]
        for item in nutrients {
            guard perUnit.updateValue(try item.nutrientValue(), forKey: item.nutrient) == nil else {
                throw JournalImportError.malformed("a recipe ingredient states one nutrient twice")
            }
        }
        return RecipeIngredient(
            id: ingredientID, name: name,
            quantity: Quantity(value: try exactDecimal(amount), unit: try UnitRegistry.unit(for: unit)),
            perUnit: perUnit, density: try density.map(exactDecimal), sourceNote: sourceNote,
            basisUnit: try basisUnit.map { try UnitRegistry.unit(for: $0) })
    }
}

public struct JournalExportRecipeNutrient: Sendable, Hashable, Codable {
    public var nutrient: String
    /// "known", "unknown", "not_applicable" or "below_threshold".
    public var state: String
    public var amount: String?
    public var unit: String?

    init(nutrient: String, value: NutrientValue) {
        self.nutrient = nutrient
        switch value {
        case .known(let number, let unit):
            (state, amount, self.unit) = ("known", DecimalText.encode(number), unit.symbol)
        case .unknown:
            (state, amount, unit) = ("unknown", nil, nil)
        case .notApplicable:
            (state, amount, unit) = ("not_applicable", nil, nil)
        case .belowReportingThreshold(let threshold):
            (state, amount, unit) = ("below_threshold", nil, threshold?.symbol)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(nutrient, forKey: .nutrient)
        try container.encode(state, forKey: .state)
        try encodeNullable(amount, forKey: .amount, in: &container)
        try encodeNullable(unit, forKey: .unit, in: &container)
    }

    func nutrientValue() throws -> NutrientValue {
        switch (state, amount, unit) {
        case ("known", let text?, let symbol?):
            return .known(try exactDecimal(text), try UnitRegistry.unit(for: symbol))
        case ("unknown", nil, nil):
            return .unknown
        case ("not_applicable", nil, nil):
            return .notApplicable
        case ("below_threshold", nil, let symbol):
            return .belowReportingThreshold(try symbol.map { try UnitRegistry.unit(for: $0) })
        default:
            throw JournalImportError.malformed("a recipe nutrient's state, amount and unit do not agree")
        }
    }
}

private func exactDecimal(_ text: String) throws -> Decimal {
    guard DecimalText.isValidDecimalText(text), let value = DecimalText.decode(text) else {
        throw JournalImportError.malformed("a recipe amount is not exact decimal text")
    }
    return value
}
