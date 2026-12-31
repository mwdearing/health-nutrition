import Foundation
import NutritionDomain

/// Whether an exported amount is a known decimal or a missing one. The journal stores a missing amount as
/// a not-a-number decimal, so the export says "unknown" instead of writing a 0 that would change the meaning.
public enum JournalExportValueState: String, Sendable, Hashable, Codable, CaseIterable {
    case known
    case unknown
}

/// One component of an exported revision. Amounts are exact decimal text, never binary floats.
public struct JournalExportComponent: Sendable, Hashable, Codable {
    public var componentID: String
    public var name: String
    /// Exact decimal text such as "40" or "37.5"; nil when the value state is unknown.
    public var amount: String?
    /// Unit symbol, for example "g" or "mL".
    public var unit: String
    public var valueState: JournalExportValueState
    /// The water share of a drink, 0 to 100 as exact decimal text; nil when the component sets none. From version 7.
    public var hydrationPercent: String?

    enum CodingKeys: String, CodingKey {
        case componentID = "component_id"
        case name
        case amount
        case unit
        case valueState = "value_state"
        case hydrationPercent = "hydration_percent"
    }

    public init(
        componentID: String, name: String, amount: String?, unit: String, valueState: JournalExportValueState,
        hydrationPercent: String? = nil
    ) {
        self.componentID = componentID
        self.name = name
        self.amount = amount
        self.unit = unit
        self.valueState = valueState
        self.hydrationPercent = hydrationPercent
    }

    public init(component: IntakeComponent) {
        self.componentID = component.componentID
        self.name = component.name
        self.unit = component.unit.symbol
        self.hydrationPercent = component.hydrationPercent.map(DecimalText.encode)
        if component.amount.isNaN {
            self.amount = nil
            self.valueState = .unknown
        } else {
            self.amount = DecimalText.encode(component.amount)
            self.valueState = .known
        }
    }

    /// Writes `amount` as an explicit `null` when it is missing. Synthesized encoding would leave the key out
    /// with `encodeIfPresent`, and the v1 schema marks `amount` as required-but-nullable.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(componentID, forKey: .componentID)
        try container.encode(name, forKey: .name)
        try encodeNullable(amount, forKey: .amount, in: &container)
        try container.encode(unit, forKey: .unit)
        try container.encode(valueState, forKey: .valueState)
        // The share is a version 7 field, so a document written as an older version leaves it out, as that version does.
        if (encoder.userInfo[exportSchemaVersionKey] as? Int ?? JournalExport.currentSchemaVersion) >= 7 {
            try encodeNullable(hydrationPercent, forKey: .hydrationPercent, in: &container)
        }
    }
}

/// Encodes an optional as the value or as an explicit JSON `null`, never by leaving the key out.
func encodeNullable<T: Encodable, Key: CodingKey>(
    _ value: T?, forKey key: Key, in container: inout KeyedEncodingContainer<Key>
) throws {
    if let value {
        try container.encode(value, forKey: key)
    } else {
        try container.encodeNil(forKey: key)
    }
}

private let exportSchemaVersionKey = CodingUserInfoKey(rawValue: "journalExportSchemaVersion")!

/// Where the recorded amounts came from: the immutable product snapshot a revision points at.
public struct JournalExportProvenance: Sendable, Hashable, Codable {
    public var snapshotID: String
    public var productID: String
    public var name: String
    public var brand: String?
    public var barcode: String?
    public var labelBasis: String
    public var catalogOrigin: String
    public var catalogVersion: String
    /// What kind of product this is. Version 2 requires it; version 1 defaults to food.
    public var kind: ProductKind

    enum CodingKeys: String, CodingKey {
        case snapshotID = "snapshot_id"
        case productID = "product_id"
        case name
        case brand
        case barcode
        case labelBasis = "label_basis"
        case catalogOrigin = "catalog_origin"
        case catalogVersion = "catalog_version"
        case kind
    }

    public init(
        snapshotID: String, productID: String, name: String, brand: String?, barcode: String?,
        labelBasis: String, catalogOrigin: String, catalogVersion: String, kind: ProductKind = .food
    ) {
        self.snapshotID = snapshotID
        self.productID = productID
        self.name = name
        self.brand = brand
        self.barcode = barcode
        self.labelBasis = labelBasis
        self.catalogOrigin = catalogOrigin
        self.catalogVersion = catalogVersion
        self.kind = kind
    }

    /// Default the kind only for version 1; a missing or null version 2 kind is a decoding error.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind: ProductKind
        if (decoder.userInfo[exportSchemaVersionKey] as? Int ?? 1) >= 2 {
            kind = try container.decode(ProductKind.self, forKey: .kind)
        } else {
            kind = try container.decodeIfPresent(ProductKind.self, forKey: .kind) ?? .food
        }
        self.init(
            snapshotID: try container.decode(String.self, forKey: .snapshotID),
            productID: try container.decode(String.self, forKey: .productID),
            name: try container.decode(String.self, forKey: .name),
            brand: try container.decodeIfPresent(String.self, forKey: .brand),
            barcode: try container.decodeIfPresent(String.self, forKey: .barcode),
            labelBasis: try container.decode(String.self, forKey: .labelBasis),
            catalogOrigin: try container.decode(String.self, forKey: .catalogOrigin),
            catalogVersion: try container.decode(String.self, forKey: .catalogVersion),
            kind: kind)
    }

    public init(product: ProductDefinition) {
        self.init(
            snapshotID: product.snapshotID, productID: product.productID, name: product.name, brand: product.brand,
            barcode: product.barcode, labelBasis: product.labelBasis, catalogOrigin: product.catalogOrigin,
            catalogVersion: product.catalogVersion, kind: product.kind)
    }

    /// `brand` and `barcode` are required-but-nullable in the schema, so both are always written, as `null`
    /// when the product has neither. `kind` is written only for version 2 and later.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(snapshotID, forKey: .snapshotID)
        try container.encode(productID, forKey: .productID)
        try container.encode(name, forKey: .name)
        try encodeNullable(brand, forKey: .brand, in: &container)
        try encodeNullable(barcode, forKey: .barcode, in: &container)
        try container.encode(labelBasis, forKey: .labelBasis)
        try container.encode(catalogOrigin, forKey: .catalogOrigin)
        try container.encode(catalogVersion, forKey: .catalogVersion)
        if (encoder.userInfo[exportSchemaVersionKey] as? Int ?? JournalExport.currentSchemaVersion) >= 2 {
            try container.encode(kind, forKey: .kind)
        }
    }
}

/// One revision. Every revision of an intake is exported, not only the current one, so the history survives.
public struct JournalExportRevision: Sendable, Hashable, Codable {
    public var number: Int
    public var createdAt: Date
    public var changeReason: String
    public var productSnapshotID: String?
    public var provenance: JournalExportProvenance?
    public var components: [JournalExportComponent]
    /// The instant this revision says the intake happened, from version 3. Nil for a revision recorded before
    /// revisions carried their own time, and for every revision read from a version 1 or 2 file: such a
    /// revision means "the entry's own time", which is what the store does with nil.
    public var occurredAt: Date?
    /// The time zone `occurredAt` was recorded in. Set exactly when `occurredAt` is.
    public var timeZoneIdentifier: String?

    enum CodingKeys: String, CodingKey {
        case number
        case createdAt = "created_at"
        case changeReason = "change_reason"
        case productSnapshotID = "product_snapshot_id"
        case provenance
        case components
        case occurredAt = "occurred_at"
        case timeZoneIdentifier = "time_zone"
    }

    public init(
        number: Int, createdAt: Date, changeReason: String, productSnapshotID: String?,
        provenance: JournalExportProvenance?, components: [JournalExportComponent],
        occurredAt: Date? = nil, timeZoneIdentifier: String? = nil
    ) {
        self.number = number
        self.createdAt = createdAt
        self.changeReason = changeReason
        self.productSnapshotID = productSnapshotID
        self.provenance = provenance
        self.components = components
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    public init(revision: IntakeRevision, provenance: JournalExportProvenance?) {
        self.init(
            number: revision.number, createdAt: revision.createdAt, changeReason: revision.changeReason,
            productSnapshotID: revision.productSnapshotID, provenance: provenance,
            components: revision.components.map(JournalExportComponent.init(component:)),
            occurredAt: revision.occurredAt, timeZoneIdentifier: revision.timeZoneIdentifier)
    }

    /// Before version 3 a revision has no time of its own, so whatever a file holds there is not read.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hasOwnTime = (decoder.userInfo[exportSchemaVersionKey] as? Int ?? 1) >= 3
        self.init(
            number: try container.decode(Int.self, forKey: .number),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            changeReason: try container.decode(String.self, forKey: .changeReason),
            productSnapshotID: try container.decodeIfPresent(String.self, forKey: .productSnapshotID),
            provenance: try container.decodeIfPresent(JournalExportProvenance.self, forKey: .provenance),
            components: try container.decode([JournalExportComponent].self, forKey: .components),
            occurredAt: try hasOwnTime ? container.decodeIfPresent(Date.self, forKey: .occurredAt) : nil,
            timeZoneIdentifier: try hasOwnTime
                ? container.decodeIfPresent(String.self, forKey: .timeZoneIdentifier) : nil)
    }

    /// `product_snapshot_id` and `provenance` are required-but-nullable in the schema, so an intake recorded
    /// by hand rather than from a product writes both as `null` instead of leaving them out. From version 3
    /// `occurred_at` and `time_zone` are written the same way: present, and `null` for a revision with no time
    /// of its own.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(number, forKey: .number)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(changeReason, forKey: .changeReason)
        try encodeNullable(productSnapshotID, forKey: .productSnapshotID, in: &container)
        try encodeNullable(provenance, forKey: .provenance, in: &container)
        try container.encode(components, forKey: .components)
        if (encoder.userInfo[exportSchemaVersionKey] as? Int ?? JournalExport.currentSchemaVersion) >= 3 {
            try encodeNullable(occurredAt, forKey: .occurredAt, in: &container)
            try encodeNullable(timeZoneIdentifier, forKey: .timeZoneIdentifier, in: &container)
        }
    }
}

/// An active intake with its whole revision history.
public struct JournalExportIntake: Sendable, Hashable, Codable {
    public var id: String
    public var category: String
    public var occurredAt: Date
    public var timeZoneIdentifier: String
    public var meal: String?
    public var note: String?
    public var currentRevision: Int
    public var revisions: [JournalExportRevision]

    enum CodingKeys: String, CodingKey {
        case id
        case category
        case occurredAt = "occurred_at"
        case timeZoneIdentifier = "time_zone"
        case meal
        case note
        case currentRevision = "current_revision"
        case revisions
    }

    public init(
        id: String, category: String, occurredAt: Date, timeZoneIdentifier: String, meal: String?, note: String?,
        currentRevision: Int, revisions: [JournalExportRevision]
    ) {
        self.id = id
        self.category = category
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.meal = meal
        self.note = note
        self.currentRevision = currentRevision
        self.revisions = revisions
    }

    /// `meal` and `note` are required-but-nullable in the schema, so an entry without them writes both as
    /// `null` rather than omitting the keys.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(category, forKey: .category)
        try container.encode(occurredAt, forKey: .occurredAt)
        try container.encode(timeZoneIdentifier, forKey: .timeZoneIdentifier)
        try encodeNullable(meal, forKey: .meal, in: &container)
        try encodeNullable(note, forKey: .note, in: &container)
        try container.encode(currentRevision, forKey: .currentRevision)
        try container.encode(revisions, forKey: .revisions)
    }
}

/// A deleted intake. The export keeps the tombstone so a later import can retract the entry instead of
/// leaving it behind as if it were still there.
public struct JournalExportTombstone: Sendable, Hashable, Codable {
    public var intakeID: String
    public var revision: Int
    public var occurredAt: Date
    public var timeZoneIdentifier: String

    enum CodingKeys: String, CodingKey {
        case intakeID = "intake_id"
        case revision
        case occurredAt = "occurred_at"
        case timeZoneIdentifier = "time_zone"
    }

    public init(intakeID: String, revision: Int, occurredAt: Date, timeZoneIdentifier: String) {
        self.intakeID = intakeID
        self.revision = revision
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    public init(intake: Intake) {
        self.init(
            intakeID: intake.id, revision: intake.currentRevision, occurredAt: intake.occurredAt,
            timeZoneIdentifier: intake.timeZoneIdentifier)
    }
}

/// A favorite, exported as the stored template it is, never as a link to an intake.
public struct JournalExportFavorite: Sendable, Hashable, Codable {
    public var id: String
    public var displayName: String
    public var category: String
    public var meal: String?
    public var productSnapshotID: String?
    public var components: [JournalExportComponent]
    /// True when the favorite repeats with its product kept out of Library, from version 10. Absent (false) in an
    /// earlier document and in every favorite that is saved to Library, so only the favorites kept out carry it.
    public var keptOutOfLibrary: Bool = false

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case category
        case meal
        case productSnapshotID = "product_snapshot_id"
        case components
        case keptOutOfLibrary = "kept_out_of_library"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        category = try container.decode(String.self, forKey: .category)
        meal = try container.decodeIfPresent(String.self, forKey: .meal)
        productSnapshotID = try container.decodeIfPresent(String.self, forKey: .productSnapshotID)
        components = try container.decode([JournalExportComponent].self, forKey: .components)
        keptOutOfLibrary = try container.decodeIfPresent(Bool.self, forKey: .keptOutOfLibrary) ?? false
    }

    public init(
        id: String, displayName: String, category: String, meal: String?, productSnapshotID: String?,
        components: [JournalExportComponent]
    ) {
        self.id = id
        self.displayName = displayName
        self.category = category
        self.meal = meal
        self.productSnapshotID = productSnapshotID
        self.components = components
    }

    /// A stored favorite holds decimal text that the favorites store does not itself validate. Writing a
    /// malformed or inexact amount as `value_state: known` would produce a document that cannot be restored.
    public init(favorite: FavoriteTemplate) throws {
        self.init(
            id: favorite.id, displayName: favorite.displayName, category: favorite.category, meal: favorite.meal,
            productSnapshotID: favorite.productSnapshotID,
            components: try favorite.components.map { component in
                guard DecimalText.isValidDecimalText(component.amountText),
                      DecimalText.decode(component.amountText) != nil else {
                    throw JournalExportError.malformedFavoriteAmount(favorite.id, component.amountText)
                }
                if let share = component.hydrationPercentText {
                    guard DecimalText.isValidDecimalText(share), let value = DecimalText.decode(share),
                          value >= 0, value <= 100
                    else {
                        throw JournalExportError.malformedFavoriteAmount(favorite.id, share)
                    }
                }
                return JournalExportComponent(
                    componentID: component.componentID, name: component.name, amount: component.amountText,
                    unit: component.unitSymbol, valueState: .known, hydrationPercent: component.hydrationPercentText)
            })
    }

    /// `meal` and `product_snapshot_id` are required-but-nullable in the schema and are always written.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(category, forKey: .category)
        try encodeNullable(meal, forKey: .meal, in: &container)
        try encodeNullable(productSnapshotID, forKey: .productSnapshotID, in: &container)
        try container.encode(components, forKey: .components)
        if keptOutOfLibrary { try container.encode(true, forKey: .keptOutOfLibrary) }
    }
}

/// One daily goal, from version 8: the nutrient key, its target as exact decimal text and the unit symbol.
public struct JournalExportGoal: Sendable, Hashable, Codable {
    public var nutrient: String
    public var target: String
    public var unit: String

    public init(nutrient: String, target: String, unit: String) {
        self.nutrient = nutrient
        self.target = target
        self.unit = unit
    }
}

/// One medication in the log, from version 9: its identifier, its name, the unit every dose is counted in, its
/// schedule in days and whether it is archived. An archived medication is exported too, so nothing is left out.
public struct JournalExportMedication: Sendable, Hashable, Codable {
    /// The medication's identifier, a UUID string.
    public var id: String
    /// The name the person gave the medication.
    public var name: String
    /// The unit symbol every dose is counted in: `mg`, `mcg`, `mL` or `units`.
    public var unit: String
    /// The days between doses, 1 to 28, or nil when the medication has no schedule. Written as null, never left out.
    public var scheduleDays: Int?
    /// True when the medication is archived.
    public var isArchived: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case unit
        case scheduleDays = "schedule_days"
        case isArchived = "is_archived"
    }

    public init(id: String, name: String, unit: String, scheduleDays: Int?, isArchived: Bool) {
        self.id = id
        self.name = name
        self.unit = unit
        self.scheduleDays = scheduleDays
        self.isArchived = isArchived
    }

    /// Copies a stored medication, with its identifier as a UUID string and its unit's raw value.
    public init(medication: Medication) {
        self.init(
            id: medication.id.uuidString, name: medication.name, unit: medication.unit.rawValue,
            scheduleDays: medication.scheduleDays, isArchived: medication.isArchived)
    }

    /// Writes `schedule_days` as an explicit `null` when there is no schedule.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(unit, forKey: .unit)
        try encodeNullable(scheduleDays, forKey: .scheduleDays, in: &container)
        try container.encode(isArchived, forKey: .isArchived)
    }
}

/// One medication dose in the log, from version 9: the dose's identifier, the medication it belongs to, when it was
/// taken and in which time zone, its exact amount and unit, and the site and note the person typed. The site is the
/// person's own data, so the export keeps it even though the app does not show it.
public struct JournalExportMedicationDose: Sendable, Hashable, Codable {
    /// The dose's identifier, a UUID string.
    public var id: String
    /// The identifier of the medication this dose belongs to, a UUID string.
    public var medicationID: String
    /// When the dose was taken, written in UTC with microseconds like every exported date.
    public var takenAt: Date
    /// The time zone identifier the dose was logged in, for example `Europe/Berlin`.
    public var timeZone: String
    /// The amount as exact decimal text, never grouped and never a binary float.
    public var amount: String
    /// The unit symbol the amount is counted in: the unit the dose was logged in. A dose logged before its medication's
    /// unit changed keeps the old unit.
    public var unit: String
    /// Where the dose was given, as the person typed it, or nil. Written as null, never left out.
    public var site: String?
    /// The person's note on the dose, or nil. Written as null, never left out.
    public var note: String?

    enum CodingKeys: String, CodingKey {
        case id
        case medicationID = "medication_id"
        case takenAt = "taken_at"
        case timeZone = "time_zone"
        case amount
        case unit
        case site
        case note
    }

    public init(
        id: String, medicationID: String, takenAt: Date, timeZone: String, amount: String, unit: String,
        site: String?, note: String?
    ) {
        self.id = id
        self.medicationID = medicationID
        self.takenAt = takenAt
        self.timeZone = timeZone
        self.amount = amount
        self.unit = unit
        self.site = site
        self.note = note
    }

    /// Copies a stored dose, with its amount as exact decimal text and its unit's raw value.
    public init(dose: MedicationDose) {
        self.init(
            id: dose.id.uuidString, medicationID: dose.medicationID.uuidString, takenAt: dose.takenAt,
            timeZone: dose.timeZoneIdentifier, amount: DecimalText.encode(dose.amount), unit: dose.unit.rawValue,
            site: dose.site, note: dose.note)
    }

    /// Writes `site` and `note` as explicit `null` when they are not set.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(medicationID, forKey: .medicationID)
        try container.encode(takenAt, forKey: .takenAt)
        try container.encode(timeZone, forKey: .timeZone)
        try container.encode(amount, forKey: .amount)
        try container.encode(unit, forKey: .unit)
        try encodeNullable(site, forKey: .site, in: &container)
        try encodeNullable(note, forKey: .note, in: &container)
    }
}

/// The unit one component of an entry or a favorite was logged in, from version 6: `intake_id` (the id of the
/// entry, or of the favorite made from it), `component_id` and the unit's `unit` symbol (`tsp`, `tbsp`, `cup` or
/// `fl oz`). The component's own amount is still stored in milliliters.
public struct JournalExportLoggedUnit: Sendable, Hashable, Codable {
    public var intakeID: String
    public var componentID: String
    public var unit: String

    public init(intakeID: String, componentID: String, unit: String) {
        self.intakeID = intakeID
        self.componentID = componentID
        self.unit = unit
    }

    enum CodingKeys: String, CodingKey {
        case intakeID = "intake_id"
        case componentID = "component_id"
        case unit
    }
}

/// A saved meal, exported as the named group of templates it is. Each item has the shape of a favorite and
/// states no meal of its own (`meal` is `null`); the group's `meal` applies to all of them.
public struct JournalExportSavedMeal: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    /// A `MealLabel` raw value, or `null` for none.
    public var meal: String?
    /// In the order the meal was saved, which is the order its items are logged.
    public var items: [JournalExportFavorite]

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case meal
        case items
    }

    public init(id: String, name: String, meal: String?, items: [JournalExportFavorite]) {
        self.id = id
        self.name = name
        self.meal = meal
        self.items = items
    }

    /// An item's amounts are written as a favorite's are, so an inexact one is refused here, not on restore.
    public init(savedMeal: JournalSavedMeal) throws {
        self.init(
            id: savedMeal.id, name: savedMeal.name, meal: savedMeal.meal?.rawValue,
            items: try savedMeal.items.map { try JournalExportFavorite(favorite: $0) })
    }

    /// `meal` is required-but-nullable in the schema and is always written.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try encodeNullable(meal, forKey: .meal, in: &container)
        try container.encode(items, forKey: .items)
    }
}

/// The exported document, schema version 11. See `contracts/journal-export/v11.schema.json`.
///
/// A new field needs a new schema version: an existing version never gains or changes a field, so a reader
/// written against version 1 keeps working. This build writes version 11 and reads versions 1 to 11, so a backup
/// taken before the product kind, a revision's own time, saved meals, goals or the medication log existed still
/// restores. Version 3 is
/// also what tells an older build to stop: a build that reads only versions 1 and 2 refuses the file by its
/// version, instead of refusing a newer unit symbol (`gummy`, `piece`) partway through as a corrupt amount.
/// Version 4 adds `saved_meals`, so a build that reads at most version 3 refuses a backup holding them rather
/// than restore it without them.
public struct JournalExport: Sendable, Hashable, Codable {
    /// The only schema version this build writes. Bump it when the shape changes.
    public static let currentSchemaVersion = 11

    /// Every version this build reads, in the order they were written.
    ///
    /// Version 1 is here because its documents are still backups people hold: it has no product kind and
    /// nothing else this build cannot read, so a reader that refused it would refuse a person's own
    /// backup. Anything outside this set is refused by value rather than by shape.
    public static let readableSchemaVersions: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, currentSchemaVersion]

    public var schemaVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var intakes: [JournalExportIntake]
    public var tombstones: [JournalExportTombstone]
    public var favorites: [JournalExportFavorite]
    /// Every product snapshot the document refers to, sorted by snapshot id. Revisions carry their own copy
    /// in `provenance`; this list is what lets a favorite outlive the intakes it came from, so a later import
    /// can repeat it without the catalog.
    public var products: [JournalExportProvenance]
    /// The saved meals, from version 4, in the list's own order. Empty for a document of an earlier version,
    /// which has no such field.
    public var savedMeals: [JournalExportSavedMeal]
    /// The intakes whose product is kept out of Library > Products, from version 5, sorted. Empty for a document
    /// of an earlier version, which has no such field, so every entry in it is saved to Library.
    public var keptOutOfLibrary: [String]
    /// The unit each component was logged in, from version 6, sorted by intake then component. Empty for a document
    /// of an earlier version, which has no such field, so every amount in it reads in the unit it is stored in.
    public var loggedUnits: [JournalExportLoggedUnit]
    /// The daily goals, from version 8, sorted by nutrient. Empty for a document of an earlier version.
    public var goals: [JournalExportGoal]
    /// Every medication, archived ones included, from version 9, sorted by id. Empty for an earlier version.
    public var medications: [JournalExportMedication]
    /// Every medication dose, from version 9, sorted by id. Empty for a document of an earlier version.
    public var medicationDoses: [JournalExportMedicationDose]
    /// Every recipe that is not deleted, with its versions, from version 11, sorted by id. Empty for an earlier version.
    public var recipes: [JournalExportRecipe]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case exportedAt = "exported_at"
        case appVersion = "app_version"
        case intakes
        case tombstones
        case favorites
        case products
        case savedMeals = "saved_meals"
        case keptOutOfLibrary = "kept_out_of_library"
        case loggedUnits = "logged_units"
        case goals
        case medications
        case medicationDoses = "medication_doses"
        case recipes
    }

    public init(
        schemaVersion: Int = JournalExport.currentSchemaVersion, exportedAt: Date, appVersion: String,
        intakes: [JournalExportIntake], tombstones: [JournalExportTombstone], favorites: [JournalExportFavorite],
        products: [JournalExportProvenance] = [], savedMeals: [JournalExportSavedMeal] = [],
        keptOutOfLibrary: [String] = [], loggedUnits: [JournalExportLoggedUnit] = [],
        goals: [JournalExportGoal], medications: [JournalExportMedication] = [],
        medicationDoses: [JournalExportMedicationDose] = [], recipes: [JournalExportRecipe] = []
    ) {
        self.recipes = recipes
        self.goals = goals
        self.medications = medications
        self.medicationDoses = medicationDoses
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.intakes = intakes
        self.tombstones = tombstones
        self.favorites = favorites
        self.products = products
        self.savedMeals = savedMeals
        self.keptOutOfLibrary = keptOutOfLibrary
        self.loggedUnits = loggedUnits
    }

    /// `saved_meals` is read only from version 4. The importer's shape check has already refused it in an
    /// earlier version, and requires it in version 4.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        appVersion = try container.decode(String.self, forKey: .appVersion)
        intakes = try container.decode([JournalExportIntake].self, forKey: .intakes)
        tombstones = try container.decode([JournalExportTombstone].self, forKey: .tombstones)
        favorites = try container.decode([JournalExportFavorite].self, forKey: .favorites)
        products = try container.decode([JournalExportProvenance].self, forKey: .products)
        savedMeals = schemaVersion >= 4
            ? try container.decode([JournalExportSavedMeal].self, forKey: .savedMeals) : []
        keptOutOfLibrary = schemaVersion >= 5
            ? try container.decode([String].self, forKey: .keptOutOfLibrary) : []
        loggedUnits = schemaVersion >= 6
            ? try container.decode([JournalExportLoggedUnit].self, forKey: .loggedUnits) : []
        // Absent means no goals, so a backup written before version 8, or one that simply has none, still reads.
        goals = try container.decodeIfPresent([JournalExportGoal].self, forKey: .goals) ?? []
        // Absent means no medication log, so a backup written before version 9, or one with none, still reads.
        medications = try container.decodeIfPresent([JournalExportMedication].self, forKey: .medications) ?? []
        medicationDoses = try container.decodeIfPresent(
            [JournalExportMedicationDose].self, forKey: .medicationDoses) ?? []
        recipes = schemaVersion >= 11
            ? try container.decodeIfPresent([JournalExportRecipe].self, forKey: .recipes) ?? [] : []
    }

    /// `saved_meals` is written only for version 4 and later, so a document of an earlier version keeps the
    /// shape its schema allows.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(exportedAt, forKey: .exportedAt)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(intakes, forKey: .intakes)
        try container.encode(tombstones, forKey: .tombstones)
        try container.encode(favorites, forKey: .favorites)
        try container.encode(products, forKey: .products)
        if schemaVersion >= 4 { try container.encode(savedMeals, forKey: .savedMeals) }
        if schemaVersion >= 5 { try container.encode(keptOutOfLibrary, forKey: .keptOutOfLibrary) }
        if schemaVersion >= 6 { try container.encode(loggedUnits, forKey: .loggedUnits) }
        if schemaVersion >= 8 { try container.encode(goals, forKey: .goals) }
        // The medication log is a version 9 field, so an earlier document keeps the shape its schema allows.
        if schemaVersion >= 9 {
            try container.encode(medications, forKey: .medications)
            try container.encode(medicationDoses, forKey: .medicationDoses)
        }
        if schemaVersion >= 11 { try container.encode(recipes, forKey: .recipes) }
    }
}

public enum JournalExportError: Error, Sendable, Equatable {
    /// A revision points at a product snapshot the store no longer has.
    case missingProductSnapshot(String)
    /// The encoded bytes were not valid UTF-8 text.
    case notUTF8
    /// The document declares a schema version this build does not understand, so its fields are not read.
    case unsupportedSchemaVersion(Int)
    /// A stored favorite holds an amount that is not exact decimal text, which the schema cannot express.
    case malformedFavoriteAmount(String, String)
    /// A known component amount cannot be represented by the importer's exact Decimal parser.
    case unrepresentableKnownAmount(String)
    /// A favorite component has an unknown amount, which the importer does not accept for templates.
    case unknownFavoriteAmount(String)
    /// A revision uses a unit the importer cannot restore; the field path contains no user-provided value.
    case unknownRevisionUnit(String)
    /// `logged_units` names a unit outside the contract's four, or the same owner and component twice. Carries
    /// the field path, which contains no user-provided value.
    case invalidLoggedUnit(String)
    /// A revision with no components cannot be restored under the journal export contract.
    case emptyRevisionComponents(String, Int)
    /// An active intake without any revision history cannot be restored under the journal export contract.
    case emptyRevisionHistory(String)
    /// A date in the document cannot be represented as a finite timestamp.
    case nonFiniteDate
    /// A finite timestamp falls outside the four-digit UTC date format this export writes.
    case unrepresentableDate
    /// A stored value is empty where the journal export schema requires a nonempty string.
    case emptyRequiredField(String)
    /// A favorite uses a unit the importer cannot restore; the field path is safe to show in diagnostics.
    case unknownFavoriteUnit(String)
    /// A revision has its own instant without its time zone, or a zone without an instant, so it cannot say
    /// when the intake happened where the person was and the importer would refuse the file.
    case unpairedRevisionTime(String)
    /// A saved meal breaks a rule the importer enforces (its name, its item count, its meal, the list's size);
    /// the field path is safe to show in diagnostics.
    case invalidSavedMeal(String)
}

/// A favorite, or a saved meal's item, which has a favorite's shape: every amount known and exact, and every
/// unit one the importer can restore.
private func validateExportTemplate(_ template: JournalExportFavorite, path: String) throws {
    try requireExportText(template.id, field: "\(path).id")
    try requireExportText(template.displayName, field: "\(path).display_name")
    try requireExportText(template.category, field: "\(path).category")
    for (componentIndex, component) in template.components.enumerated() {
        let componentPath = "\(path).components[\(componentIndex)]"
        guard component.valueState == .known else {
            throw JournalExportError.unknownFavoriteAmount("\(componentPath).value_state")
        }
        try validateKnownExportAmount(component, path: "\(componentPath).amount")
        let field = "\(componentPath).unit"
        try requireExportText(component.unit, field: field)
        guard (try? MeasureUnit(symbol: component.unit)) != nil else {
            throw JournalExportError.unknownFavoriteUnit(field)
        }
    }
}

private func requireExportText(_ text: String, field: String) throws {
    guard !text.isEmpty else { throw JournalExportError.emptyRequiredField(field) }
}

private func validateExportProvenance(_ provenance: JournalExportProvenance, path: String) throws {
    try requireExportText(provenance.snapshotID, field: "\(path).snapshot_id")
    try requireExportText(provenance.productID, field: "\(path).product_id")
    try requireExportText(provenance.name, field: "\(path).name")
    try requireExportText(provenance.labelBasis, field: "\(path).label_basis")
    try requireExportText(provenance.catalogOrigin, field: "\(path).catalog_origin")
    try requireExportText(provenance.catalogVersion, field: "\(path).catalog_version")
}

private func validateKnownExportAmount(_ component: JournalExportComponent, path: String) throws {
    guard component.valueState == .known else { return }
    guard let amount = component.amount,
          DecimalText.isValidDecimalText(amount), DecimalText.decode(amount) != nil else {
        throw JournalExportError.unrepresentableKnownAmount(path)
    }
}

private func validateExportRequiredFields(_ document: JournalExport) throws {
    try requireExportText(document.appVersion, field: "app_version")
    var seenLoggedUnits = Set<String>()
    for (index, item) in document.loggedUnits.enumerated() {
        guard JournalImportV6Keys.loggedUnitSymbols.contains(item.unit), !item.intakeID.isEmpty,
            !item.componentID.isEmpty, seenLoggedUnits.insert(item.intakeID + "\u{1F}" + item.componentID).inserted
        else { throw JournalExportError.invalidLoggedUnit("logged_units[\(index)]") }
    }
    for (index, intake) in document.intakes.enumerated() {
        let path = "intakes[\(index)]"
        try requireExportText(intake.category, field: "\(path).category")
        try requireExportText(intake.timeZoneIdentifier, field: "\(path).time_zone")
        guard !intake.revisions.isEmpty else {
            throw JournalExportError.emptyRevisionHistory(intake.id)
        }
        for (revisionIndex, revision) in intake.revisions.enumerated() {
            guard !revision.components.isEmpty else {
                throw JournalExportError.emptyRevisionComponents(intake.id, revision.number)
            }
            for (componentIndex, component) in revision.components.enumerated() {
                let componentPath = "\(path).revisions[\(revisionIndex)].components[\(componentIndex)]"
                try validateKnownExportAmount(component, path: "\(componentPath).amount")
                guard (try? MeasureUnit(symbol: component.unit)) != nil else {
                    throw JournalExportError.unknownRevisionUnit("\(componentPath).unit")
                }
            }
            if let provenance = revision.provenance {
                try validateExportProvenance(provenance, path: "\(path).revisions[\(revisionIndex)].provenance")
            }
            // A revision's own time is written from version 3, and the importer takes both fields or neither.
            if document.schemaVersion >= 3 {
                switch (revision.occurredAt, revision.timeZoneIdentifier) {
                case (nil, nil):
                    break
                case (.some, .some(let zone)):
                    try requireExportText(zone, field: "\(path).revisions[\(revisionIndex)].time_zone")
                default:
                    throw JournalExportError.unpairedRevisionTime("\(path).revisions[\(revisionIndex)]")
                }
            }
        }
    }
    for (index, tombstone) in document.tombstones.enumerated() {
        try requireExportText(tombstone.timeZoneIdentifier, field: "tombstones[\(index)].time_zone")
    }
    for (index, favorite) in document.favorites.enumerated() {
        try validateExportTemplate(favorite, path: "favorites[\(index)]")
    }
    // A saved meal is written only from version 4; an earlier document must not carry one.
    guard document.schemaVersion >= 4 || document.savedMeals.isEmpty else {
        throw JournalExportError.invalidSavedMeal("saved_meals")
    }
    guard document.savedMeals.count <= JournalSavedMealLimits.maximumMeals else {
        throw JournalExportError.invalidSavedMeal("saved_meals")
    }
    for (index, savedMeal) in document.savedMeals.enumerated() {
        let path = "saved_meals[\(index)]"
        try requireExportText(savedMeal.id, field: "\(path).id")
        let name = JournalSavedMealLimits.trimmedName(savedMeal.name)
        guard !name.isEmpty, name.count <= JournalSavedMealLimits.maximumNameLength else {
            throw JournalExportError.invalidSavedMeal("\(path).name")
        }
        if let meal = savedMeal.meal, MealLabel(rawValue: meal) == nil {
            throw JournalExportError.invalidSavedMeal("\(path).meal")
        }
        guard (1...JournalSavedMealLimits.maximumItems).contains(savedMeal.items.count) else {
            throw JournalExportError.invalidSavedMeal("\(path).items")
        }
        for (itemIndex, item) in savedMeal.items.enumerated() {
            try validateExportTemplate(item, path: "\(path).items[\(itemIndex)]")
        }
    }
    for (index, product) in document.products.enumerated() {
        try validateExportProvenance(product, path: "products[\(index)]")
    }
}

/// One active intake with every one of its revisions, as read in a single pass.
public struct JournalExportIntakeSnapshot: Sendable {
    public var intake: Intake
    public var revisions: [IntakeRevision]

    public init(intake: Intake, revisions: [IntakeRevision]) {
        self.intake = intake
        self.revisions = revisions
    }
}

/// A consistent read of the whole journal: active intakes with their revisions, and deleted intakes, all as
/// of one moment.
public struct JournalSnapshot: Sendable {
    public var activeIntakes: [JournalExportIntakeSnapshot]
    public var deletedIntakes: [Intake]

    public init(activeIntakes: [JournalExportIntakeSnapshot], deletedIntakes: [Intake]) {
        self.activeIntakes = activeIntakes
        self.deletedIntakes = deletedIntakes
    }
}

/// A store that can read the journal in one pass. The exporter prefers this over separate list calls: an
/// entry deleted between two reads would otherwise be in neither the intakes nor the tombstones, and would
/// vanish from the backup without a trace.
public protocol JournalSnapshotSource: AnyObject, Sendable {
    /// Active intakes with all their revisions, plus deleted intakes, from one read.
    func readJournalSnapshot() throws -> JournalSnapshot
}

/// A store that also knows its deleted intakes. The SwiftData journal store keeps tombstones; a store that
/// cannot list them exports an empty tombstone list rather than pretending there is nothing deleted.
public protocol JournalTombstoneSource: AnyObject, Sendable {
    /// Deleted intakes, including their last revision.
    func deletedIntakes() throws -> [Intake]
}

/// Builds the export document and encodes it. No network and no upload: the bytes are handed back to the
/// caller, which may only pass them to the system share sheet or a file exporter the user opened.
public enum JournalExporter {
    /// Date stamp of the file name, in UTC so the name does not depend on where the export was made.
    public static let fileNameDateFormat = "yyyy-MM-dd-HHmmss"

    /// Reads the whole journal, its tombstones, the favorites and the saved meals, and builds the document.
    /// Collections are sorted by id so two runs over the same data produce the same document; saved meals keep
    /// the list's own order, which is the only order they have, and their items the order they are logged in.
    ///
    /// A store that offers `readJournalSnapshot()` is read in one pass, so a deletion or an edit that lands
    /// mid-export cannot leave an entry in neither the intakes nor the tombstones.
    public static func makeExport(
        store: JournalStore, favorites: FavoritesStore? = nil, savedMeals: JournalSavedMealsStore? = nil,
        goals: GoalStore, medications: MedicationStore? = nil, recipes: RecipeStore? = nil, appVersion: String,
        exportedAt: Date
    ) throws -> JournalExport {
        let goalList = try goals.goals().map {
            JournalExportGoal(nutrient: $0.nutrient, target: DecimalText.encode($0.target), unit: $0.unit.symbol)
        }.sorted { $0.nutrient < $1.nutrient }
        // The whole medication log, archived medications and every dose. A store that cannot be read throws, so the
        // export fails rather than writing a file that silently lacks the log. The doses are read first and the
        // medications second, and a dose goes out only with its medication: a medication removed between the two reads
        // takes its doses with it in the store, so a file never names a medication it does not carry.
        var medicationList: [JournalExportMedication] = []
        var medicationDoseList: [JournalExportMedicationDose] = []
        if let medications {
            let doses = try medications.allDoses()
            let stored = try medications.medications()
            let storedIDs = Set(stored.map(\.id))
            medicationList = stored.map { JournalExportMedication(medication: $0) }.sorted { $0.id < $1.id }
            medicationDoseList = doses.filter { storedIDs.contains($0.medicationID) }
                .map { JournalExportMedicationDose(dose: $0) }
                .sorted { $0.id < $1.id }
        }
        // Deleted recipes are left out, as `list()` leaves them out. A row that cannot be read has nothing to write, so
        // it is left out too and the recipe goes out on the versions that can be read.
        let recipeList = try recipes.map { store -> [JournalExportRecipe] in
            try store.list().recipes
                .map { JournalExportRecipe(versions: try store.versions(of: $0.recipeID)) }
                .filter { !$0.versions.isEmpty }
                .sorted { $0.recipeID < $1.recipeID }
        } ?? []
        let snapshot: JournalSnapshot?
        if let source = store as? JournalSnapshotSource {
            snapshot = try source.readJournalSnapshot()
        } else {
            snapshot = nil
        }
        let intakeSnapshots: [JournalExportIntakeSnapshot]
        let deletedIntakes: [Intake]
        if let snapshot {
            intakeSnapshots = snapshot.activeIntakes
            deletedIntakes = snapshot.deletedIntakes
        } else {
            // A store without a snapshot API is read call by call. Nothing can promise atomicity there, so
            // the journal store implements `JournalSnapshotSource` instead.
            var collected: [JournalExportIntakeSnapshot] = []
            for intake in try store.activeIntakes() where intake.lifecycle == .active {
                collected.append(
                    JournalExportIntakeSnapshot(intake: intake, revisions: try store.revisions(of: intake.id)))
            }
            intakeSnapshots = collected
            deletedIntakes = try (store as? JournalTombstoneSource)?.deletedIntakes() ?? []
        }

        // Every snapshot the document refers to, so a restore never has to ask the catalog for it.
        var productsByID: [String: JournalExportProvenance] = [:]
        var intakes: [JournalExportIntake] = []
        for item in intakeSnapshots {
            let intake = item.intake
            var revisions: [JournalExportRevision] = []
            for revision in item.revisions {
                guard !revision.components.isEmpty else {
                    throw JournalExportError.emptyRevisionComponents(intake.id, revision.number)
                }
                var provenance: JournalExportProvenance?
                if let snapshotID = revision.productSnapshotID {
                    // A snapshot is immutable, so one that is already resolved needs no second query. A long
                    // journal that keeps using the same product would otherwise cost one fetch per revision.
                    let resolved: JournalExportProvenance
                    if let cached = productsByID[snapshotID] {
                        resolved = cached
                    } else {
                        guard let product = try store.readProduct(snapshotID: snapshotID)?.product else {
                            throw JournalExportError.missingProductSnapshot(snapshotID)
                        }
                        resolved = JournalExportProvenance(product: product)
                        productsByID[snapshotID] = resolved
                    }
                    provenance = resolved
                }
                revisions.append(JournalExportRevision(revision: revision, provenance: provenance))
            }
            intakes.append(
                JournalExportIntake(
                    id: intake.id, category: intake.category, occurredAt: intake.occurredAt,
                    timeZoneIdentifier: intake.timeZoneIdentifier, meal: intake.meal, note: intake.note,
                    currentRevision: intake.currentRevision, revisions: revisions))
        }
        var favoriteList: [JournalExportFavorite] = []
        if let favorites {
            let keptFavoriteIDs = try (store as? JournalFavoriteExclusions)?.favoriteIDsNotSavedToLibrary() ?? []
            favoriteList = try favorites.list().map { favorite in
                var exported = try JournalExportFavorite(favorite: favorite)
                exported.keptOutOfLibrary = keptFavoriteIDs.contains(favorite.id)
                return exported
            }
            // A favorite keeps the product it was made from even when every intake that used it is deleted,
            // because repeating the favorite later needs the snapshot and not just the id.
            for favorite in favoriteList {
                guard let snapshotID = favorite.productSnapshotID, productsByID[snapshotID] == nil else { continue }
                guard let product = try store.readProduct(snapshotID: snapshotID)?.product else {
                    throw JournalExportError.missingProductSnapshot(snapshotID)
                }
                productsByID[snapshotID] = JournalExportProvenance(product: product)
            }
        }
        // Only the entries this export writes: a choice for an entry not in the export has nothing to point at.
        let exportedIDs = Set(intakes.map(\.id))
        let keptOutOfLibraryIDs = try (store as? JournalLibraryExclusions)?.intakeIDsNotSavedToLibrary()
            .filter { exportedIDs.contains($0) } ?? []
        var savedMealList: [JournalExportSavedMeal] = []
        if let savedMeals {
            savedMealList = try savedMeals.journalSavedMeals().map { try JournalExportSavedMeal(savedMeal: $0) }
            // A saved-meal item kept out of Library carries the same flag a favorite does, by its own id.
            let keptItemIDs = try (store as? JournalFavoriteExclusions)?.favoriteIDsNotSavedToLibrary() ?? []
            for mealIndex in savedMealList.indices {
                for itemIndex in savedMealList[mealIndex].items.indices {
                    savedMealList[mealIndex].items[itemIndex].keptOutOfLibrary =
                        keptItemIDs.contains(savedMealList[mealIndex].items[itemIndex].id)
                }
            }
            // An item keeps its product for the reason a favorite does: logging the meal again needs the snapshot.
            for item in savedMealList.flatMap(\.items) {
                guard let snapshotID = item.productSnapshotID, productsByID[snapshotID] == nil else { continue }
                guard let product = try store.readProduct(snapshotID: snapshotID)?.product else {
                    throw JournalExportError.missingProductSnapshot(snapshotID)
                }
                productsByID[snapshotID] = JournalExportProvenance(product: product)
            }
        }
        let exportedOwnerIDs = exportedIDs.union(favoriteList.map(\.id))
            .union(savedMealList.flatMap(\.items).map(\.id))
        let loggedUnitList = try (store as? JournalLoggedUnits)?.loggedUnits()
            .filter {
                exportedOwnerIDs.contains($0.intakeID) && JournalImportV6Keys.loggedUnitSymbols.contains($0.unit.symbol)
            }
            .map { JournalExportLoggedUnit(intakeID: $0.intakeID, componentID: $0.componentID, unit: $0.unit.symbol) }
            .sorted { ($0.intakeID, $0.componentID) < ($1.intakeID, $1.componentID) } ?? []
        let document = JournalExport(
            exportedAt: exportedAt, appVersion: appVersion,
            intakes: intakes.sorted { $0.id < $1.id },
            tombstones: deletedIntakes.map { JournalExportTombstone(intake: $0) }.sorted { $0.intakeID < $1.intakeID },
            // Favorites are sorted by id so two runs over the same favorites produce the same bytes: the favorites
            // store lists newest first, which would otherwise make the order depend on when things were added.
            favorites: favoriteList.sorted { $0.id < $1.id },
            products: productsByID.values.sorted { $0.snapshotID < $1.snapshotID },
            savedMeals: savedMealList,
            keptOutOfLibrary: keptOutOfLibraryIDs.sorted(), loggedUnits: loggedUnitList, goals: goalList,
            medications: medicationList, medicationDoses: medicationDoseList, recipes: recipeList)
        try validateExportRequiredFields(document)
        return document
    }

    /// Deterministic JSON: sorted keys and ISO-8601 dates with microsecond precision, so the same journal
    /// encodes to the same bytes and no timestamp is rounded on its way out.
    public static func encode(_ export: JournalExport) throws -> Data {
        try validateExportRequiredFields(export)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.userInfo[exportSchemaVersionKey] = export.schemaVersion
        // One formatter for the whole run: building a `DateFormatter` is the expensive part of formatting a
        // date, and encoding is synchronous on the calling thread, so this one is only ever used here.
        let formatter = dateFormatter()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(microsecondText(from: date, using: formatter))
        }
        return try encoder.encode(export)
    }

    /// The document as UTF-8 text, for a preview or a test.
    public static func json(_ export: JournalExport) throws -> String {
        let data = try encode(export)
        guard let text = String(data: data, encoding: .utf8) else { throw JournalExportError.notUTF8 }
        return text
    }

    /// Reads a document back, with the same date strategy the writer uses. Millisecond and whole-second dates
    /// are still accepted, so a file written by an earlier build of this app imports cleanly.
    ///
    /// A document that declares a version outside `readableSchemaVersions` is refused: this reader does
    /// not know what its extra or changed fields mean, and guessing would silently drop data.
    public static func decode(_ data: Data) throws -> JournalExport {
        let decoder = JSONDecoder()
        struct VersionHeader: Decodable {
            let schema_version: Int
        }
        let version = try JSONDecoder().decode(VersionHeader.self, from: data).schema_version
        guard JournalExport.readableSchemaVersions.contains(version) else {
            throw JournalExportError.unsupportedSchemaVersion(version)
        }
        decoder.userInfo[exportSchemaVersionKey] = version
        // One set of readers for the whole run; see `encode` for why they are not rebuilt per date.
        let formatter = dateFormatter()
        let fallback = wholeSecondFormatter()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = date(
                fromExportedText: text, schemaVersion: version, using: formatter, fallback: fallback
            ) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "not an ISO-8601 date: \(text)")
        }
        let document = try decoder.decode(JournalExport.self, from: data)
        guard JournalExport.readableSchemaVersions.contains(document.schemaVersion) else {
            throw JournalExportError.unsupportedSchemaVersion(document.schemaVersion)
        }
        return document
    }

    /// The whole-second part of an exported date, in UTC. The fractional part is written and read by this
    /// module rather than by the formatter.
    public static let secondsDateFormat = "yyyy-MM-dd'T'HH:mm:ss"

    /// Builds the one `DateFormatter` a run of `encode` or `decode` uses. Building a formatter is the expensive
    /// part of formatting a date, so a run builds one and reuses it; encoding and decoding are synchronous on
    /// the calling thread, so nothing else can reach it.
    ///
    /// This is a seam so a test can count the formatters a run builds. Production code never assigns it.
    nonisolated(unsafe) public static var dateFormatter: () -> DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = secondsDateFormat
        return formatter
    }

    /// Whole-second ISO-8601 in UTC, used as a fallback for text that carries a zone offset rather than a `Z`,
    /// which this module never writes but another writer might.
    static func wholeSecondFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    /// An exported date as ISO-8601 in UTC with exactly six fractional digits, for example
    /// `2024-01-14T20:30:00.123400Z`.
    ///
    /// The six digits are computed here rather than asked of the formatter. `DateFormatter` only ever writes
    /// three fractional digits, no matter how many `S` the format string has, and `ISO8601DateFormatter`'s
    /// `.withFractionalSeconds` does the same, so both would round a timestamp to the nearest millisecond and
    /// could move two entries onto the same instant. A `Date` is a floating-point count of seconds, and an
    /// epoch value near 1.7e9 spends ten of its sixteen significant decimal digits on the whole seconds, so six
    /// fractional digits is the finest text that still parses back to the same instant. The schema describes the
    /// dates as `format: date-time`, which RFC 3339 allows at any fractional length.
    static func microsecondText(from date: Date, using formatter: DateFormatter) throws -> String {
        let interval = date.timeIntervalSince1970
        guard interval.isFinite else { throw JournalExportError.nonFiniteDate }
        let whole = interval.rounded(.down)
        // This export's existing contract floors seconds and rounds the positive remainder, so exact
        // negative half-microseconds round toward positive infinity (for example, -0.5 μs becomes epoch).
        var microseconds = Int(((interval - whole) * 1_000_000).rounded())
        var seconds = whole
        if microseconds >= 1_000_000 {
            // Rounding up out of the fraction carries into the next second.
            microseconds -= 1_000_000
            seconds += 1
        }
        let digits = String(format: "%06d", microseconds)
        let secondDate = Date(timeIntervalSince1970: seconds)
        guard seconds.isFinite, seconds >= earliestLegacyExportableUTCSecond,
              seconds <= latestExportableUTCSecond else {
            throw JournalExportError.unrepresentableDate
        }
        let formatted = formatter.string(from: secondDate)
        // Versions 1 and 2 wrote Foundation's historical Julian/Gregorian calendar text. Keep doing so
        // while those versions remain current, or a backup made before the cutover would restore to a
        // different instant. The round-trip also prevents Foundation from normalizing an unrepresentable
        // calendar date at the year boundaries.
        guard let legacyDate = legacyUTCDate(fromWholeSecondText: formatted, using: formatter),
              legacyDate.timeIntervalSince1970 == seconds else {
            throw JournalExportError.unrepresentableDate
        }
        return "\(formatted).\(digits)Z"
    }

    /// Reads back fractional dates from earlier builds and other RFC-3339 writers. Fractions are converted
    /// with a bounded decimal accumulator, while leading zeroes do not consume the significant-digit bound.
    static func date(
        fromExportedText text: String,
        schemaVersion: Int,
        using formatter: DateFormatter,
        fallback: ISO8601DateFormatter
    ) -> Date? {
        guard hasSupportedFourDigitYearPrefix(text) else { return nil }
        let dot = text.firstIndex(of: ".")
        let digits: Substring?
        let secondsText: String
        if let dot {
            let zoneStart = text[text.index(after: dot)...].firstIndex {
                $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-"
            }
            guard let zoneStart else { return nil }
            let fractionEnd = zoneStart
            let fraction = text[text.index(after: dot)..<fractionEnd]
            // ASCII digits only. A digit followed by a combining mark is one `Character` that still sorts
            // between "0" and "9", and the fraction reader below would trap on it.
            guard !fraction.isEmpty, fraction.allSatisfy({ $0.isASCII && $0 >= "0" && $0 <= "9" }) else { return nil }
            digits = fraction
            let zone = String(text[zoneStart...])
            guard isValidRFC3339Zone(zone) else { return nil }
            secondsText = String(text[..<dot]) + zone
        } else {
            guard text.count > 19 else { return nil }
            let zoneStart = text.index(text.startIndex, offsetBy: 19)
            guard isValidRFC3339Zone(String(text[zoneStart...])) else { return nil }
            digits = nil
            secondsText = text
        }

        let seconds: Date
        // Every version this build reads, the one it writes included: the writer still uses that calendar.
        let usesLegacyUTCCalendar = JournalExport.readableSchemaVersions.contains(schemaVersion)
            && (secondsText.hasSuffix("Z") || secondsText.hasSuffix("z"))
        if hasCanonicalISOWholeSecondShape(secondsText) {
            // V1-v4 backups are written and read with Foundation's historical Julian/Gregorian calendar (the
            // writer still uses it, so the version this build writes has to read it the same way).
            // Keep that meaning for the schemas people already hold, while requiring a formatter round-trip
            // so invalid or normalized calendar dates are still refused.
            if usesLegacyUTCCalendar {
                guard let parsed = legacyUTCDate(
                    fromWholeSecondText: String(secondsText.dropLast()), using: formatter) else { return nil }
                seconds = parsed
            } else {
                // A canonical four-digit timestamp that fails strict Gregorian parsing is invalid. Do not
                // let DateFormatter normalize it (for example, February 29 in a non-leap Gregorian year).
                guard let parsed = prolepticUTCDate(fromWholeSecondText: secondsText) else { return nil }
                seconds = parsed
            }
        } else {
            guard let parsed = formatter.date(from: secondsText) ?? fallback.date(from: secondsText) else {
                return nil
            }
            seconds = parsed
        }

        // Explicit offsets remain subject to the strict proleptic four-digit UTC range. Only legacy
        // UTC Z/z timestamps use the earlier Julian-calendar year-one boundary.
        let earliest = usesLegacyUTCCalendar
            ? earliestLegacyExportableUTCSecond
            : earliestExportableUTCSecond
        guard let digits else { return finiteDate(seconds, earliest: earliest) }

        // All digits were validated above. Once the binary place underflows to zero, later
        // fractional digits cannot affect the representable TimeInterval, so very long valid
        // fractions remain compatible without an unbounded numeric-conversion loop.
        var scaled: TimeInterval = 0
        var place: TimeInterval = 0.1 // Date fractional seconds use TimeInterval. // lint-allow: binary-float
        for character in digits {
            if place == 0 { break }
            let digit = TimeInterval(character.wholeNumberValue!)
            scaled += digit * place
            place /= 10
        }
        return finiteDate(seconds.addingTimeInterval(scaled), earliest: earliest)
    }

    /// Parses a whole-second UTC date using Foundation's historic Gregorian cutover. Exact formatting back
    /// to the same text rejects values Foundation would otherwise normalize, including the skipped 1582 days.
    private static func legacyUTCDate(fromWholeSecondText text: String, using formatter: DateFormatter) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count == 19, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58,
              (0..<4).allSatisfy({ (48...57).contains(bytes[$0]) }),
              (0..<4).contains(where: { bytes[$0] != 48 }) else { return nil }
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date.timeIntervalSince1970.isFinite ? date : nil
    }

    private static func isValidRFC3339Zone(_ zone: String) -> Bool {
        if zone == "Z" || zone == "z" { return true }
        let bytes = Array(zone.utf8)
        guard bytes.count == 6, bytes[0] == 43 || bytes[0] == 45, bytes[3] == 58,
              [1, 2, 4, 5].allSatisfy({ (48...57).contains(bytes[$0]) }) else { return false }
        let hour = Int(bytes[1] - 48) * 10 + Int(bytes[2] - 48)
        let minute = Int(bytes[4] - 48) * 10 + Int(bytes[5] - 48)
        return hour <= 23 && minute <= 59
    }

    private static func finiteDate(_ date: Date?, earliest: TimeInterval = earliestExportableUTCSecond) -> Date? {
        guard let date else { return nil }
        let interval = date.timeIntervalSince1970
        guard interval.isFinite else { return nil }
        let whole = interval.rounded(.down)
        let microseconds = ((interval - whole) * 1_000_000).rounded()
        let exportedSecond = microseconds >= 1_000_000 ? whole + 1 : whole
        guard exportedSecond >= earliest,
              exportedSecond <= latestExportableUTCSecond else { return nil }
        return date
    }

    private static func hasCanonicalISOWholeSecondShape(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard (bytes.count == 20 || bytes.count == 25),
              bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58,
              [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18]
                .allSatisfy({ (48...57).contains(bytes[$0]) }) else { return false }
        if bytes.count == 20 { return bytes[19] == 90 || bytes[19] == 122 }
        return (bytes[19] == 43 || bytes[19] == 45) && bytes[22] == 58
            && (48...57).contains(bytes[20]) && (48...57).contains(bytes[21])
            && (48...57).contains(bytes[23]) && (48...57).contains(bytes[24])
    }

    private static func hasSupportedFourDigitYearPrefix(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 5, bytes[4] == 45,
              (0..<4).allSatisfy({ (48...57).contains(bytes[$0]) }) else { return false }
        return bytes[0..<4].contains(where: { $0 != 48 })
    }

    private static func prolepticUTCDate(fromWholeSecondText text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.count == 20 || bytes.count == 25,
              bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58 else { return nil }
        let digitPositions = [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18]
        guard digitPositions.allSatisfy({ (48...57).contains(bytes[$0]) }) else { return nil }
        func number(_ start: Int, _ count: Int) -> Int {
            bytes[start..<(start + count)].reduce(0) { $0 * 10 + Int($1 - 48) }
        }
        let year = number(0, 4)
        let month = number(5, 2)
        let day = number(8, 2)
        let hour = number(11, 2)
        let minute = number(14, 2)
        let second = number(17, 2)
        guard (1...9_999).contains(year), (1...12).contains(month),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let daysInMonth = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...daysInMonth[month - 1]).contains(day) else { return nil }

        var offset = 0
        if bytes.count == 20 {
            guard bytes[19] == 90 || bytes[19] == 122 else { return nil }
        } else {
            guard (bytes[19] == 43 || bytes[19] == 45), bytes[22] == 58,
                  (48...57).contains(bytes[20]), (48...57).contains(bytes[21]),
                  (48...57).contains(bytes[23]), (48...57).contains(bytes[24]) else { return nil }
            let offsetHour = number(20, 2)
            let offsetMinute = number(23, 2)
            guard (0...23).contains(offsetHour), (0...59).contains(offsetMinute) else { return nil }
            let sign = bytes[19] == 43 ? 1 : -1
            offset = sign * (offsetHour * 3_600 + offsetMinute * 60)
        }

        // Inverse of the proleptic-Gregorian day conversion used by the writer.
        var adjustedYear = year
        adjustedYear -= month <= 2 ? 1 : 0
        let era = adjustedYear / 400
        let yearOfEra = adjustedYear - era * 400
        let adjustedMonth = month + (month > 2 ? -3 : 9)
        let dayOfYear = (153 * adjustedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let daysSinceEpoch = era * 146_097 + dayOfEra - 719_468
        let localSeconds = daysSinceEpoch * 86_400 + hour * 3_600 + minute * 60 + second
        return Date(timeIntervalSince1970: TimeInterval(localSeconds - offset))
    }

    private static let earliestExportableUTCSecond = -62_135_596_800.0 // Proleptic 0001-01-01T00:00:00Z. // lint-allow: binary-float
    private static let earliestLegacyExportableUTCSecond = -62_135_769_600.0 // Julian 0001-01-01T00:00:00Z. // lint-allow: binary-float
    private static let latestExportableUTCSecond = 253_402_300_799.0 // 9999-12-31T23:59:59Z; Date boundary uses TimeInterval. // lint-allow: binary-float

    /// A file name such as `journal-export-2024-01-15-101500.json`.
    public static func fileName(exportedAt: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = fileNameDateFormat
        return "journal-export-\(formatter.string(from: exportedAt)).json"
    }
}
