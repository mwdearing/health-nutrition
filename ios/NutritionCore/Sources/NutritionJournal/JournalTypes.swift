import Foundation
import NutritionDomain

/// Where an intake is delivered. This module only queues the work; workers live elsewhere.
public enum JournalDestination: String, Sendable, Hashable, Codable, CaseIterable {
    case healthKit
    case relay
}

/// Delivery state of one destination for one revision.
public enum DestinationState: String, Sendable, Hashable, Codable, CaseIterable {
    case pending
    case inProgress
    case succeeded
    case needsAttention
    case disabled
}

public enum OutboxKind: String, Sendable, Hashable, Codable, CaseIterable {
    case upsert
    case delete
}

public enum IntakeLifecycle: String, Sendable, Hashable, Codable, CaseIterable {
    case active
    case deleted
}

public enum JournalError: Error, Sendable, Equatable {
    case closed
    case injectedSaveFailure
    case invalidIntakeID(String)
    case invalidComponentID(String)
    case duplicateComponentID(String)
    case invalidAmount(String)
    case unknownIntake(String)
    case intakeAlreadyExists(String)
    case intakeDeleted(String)
    /// Undo of a delete is refused: the window has passed, or a delete already reached a destination.
    case undoUnavailable(String)
    case snapshotConflict(String)
    case unknownOperation(String)
    case corruptRecord(String)
    /// A revision with no components: it states nothing, cannot be delivered and is refused by the export
    /// contract. Carries the intake id.
    case noComponents(String)
    /// An intake with an empty category, which the export contract requires to be at least one character.
    /// Carries the intake id.
    case emptyCategory(String)
    /// An edit made against a revision the caller read, refused because the entry has a newer revision since.
    /// Carries the intake id.
    case staleRevision(String)
}

/// Validation of the identifiers used in the intake-context contract.
public enum JournalValidation {
    /// Component ids are slugs: `[a-z0-9][a-z0-9._-]{0,63}`, the whole string.
    public static func isValidComponentID(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = componentIDExpression.firstMatch(in: value, options: [], range: range) else {
            return false
        }
        return match.range == range
    }

    /// Intake ids are lowercase UUIDs.
    public static func isValidIntakeID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil && value == value.lowercased()
    }

    private static let componentIDExpression: NSRegularExpression = {
        // The pattern is a constant, so construction cannot fail.
        try! NSRegularExpression(pattern: "\\A[a-z0-9][a-z0-9._-]{0,63}\\z", options: [])
    }()
}

/// Exact decimal text, independent of the device locale.
enum DecimalText {
    /// True when `text` is the exact form the export schema allows: an optional minus sign, digits, and at
    /// most one fractional part. `Decimal(string:)` alone is too permissive for the contract, because it
    /// accepts forms such as `"1.2.3"` in some locales.
    static func isValidDecimalText(_ text: String) -> Bool {
        text.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
    }
    static let locale = Locale(identifier: "en_US_POSIX")

    static func encode(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).description(withLocale: locale)
    }

    static func decode(_ text: String) -> Decimal? {
        guard let sourceValue = exactValueKey(text) else { return nil }
        let value = Decimal(string: text, locale: locale)
        guard let value, !value.isNaN else { return nil }
        // Foundation accepts some malformed prefixes and silently rounds values that exceed Decimal's
        // precision or range. Compare the normalized numeric value with its Decimal rendering so a
        // successful parse is also a lossless parse.
        guard let decodedValue = exactValueKey(encode(value)), sourceValue == decodedValue else { return nil }
        return value
    }

    /// A normalized numeric key whose coefficient fits Decimal's significant-digit capacity.
    /// Foundation's Decimal parser and the encode/decode comparison decide the representable exponent
    /// range; a bound on the adjusted exponent would reject valid boundary values.
    /// Trailing zeros change place value but do not use Decimal's significant-digit capacity.
    private static func exactValueKey(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty else { return nil }
        var index = 0
        var negative = false
        if bytes[index] == 45 || bytes[index] == 43 {
            negative = bytes[index] == 45
            index += 1
        }

        let integerStart = index
        while index < bytes.count, isASCIIDigit(bytes[index]) { index += 1 }
        let integerDigits = Array(bytes[integerStart..<index])
        var fractionDigits: [UInt8] = []
        if index < bytes.count, bytes[index] == 46 {
            index += 1
            let fractionStart = index
            while index < bytes.count, isASCIIDigit(bytes[index]) { index += 1 }
            fractionDigits = Array(bytes[fractionStart..<index])
        }
        guard !integerDigits.isEmpty || !fractionDigits.isEmpty else { return nil }

        var literalExponent = 0
        if index < bytes.count, bytes[index] == 101 || bytes[index] == 69 {
            index += 1
            var exponentIsNegative = false
            if index < bytes.count, bytes[index] == 45 || bytes[index] == 43 {
                exponentIsNegative = bytes[index] == 45
                index += 1
            }
            let exponentStart = index
            var magnitude = 0
            while index < bytes.count, isASCIIDigit(bytes[index]) {
                magnitude = min(1_000_000, magnitude * 10 + Int(bytes[index] - 48))
                index += 1
            }
            guard index > exponentStart else { return nil }
            literalExponent = exponentIsNegative ? -magnitude : magnitude
        }
        guard index == bytes.count else { return nil }

        let digits = integerDigits + fractionDigits
        var leadingZeroCount = 0
        while leadingZeroCount < digits.count, digits[leadingZeroCount] == 48 { leadingZeroCount += 1 }
        guard leadingZeroCount < digits.count else { return "0" }
        var significantEnd = digits.count
        while significantEnd > leadingZeroCount, digits[significantEnd - 1] == 48 { significantEnd -= 1 }
        let significantCount = significantEnd - leadingZeroCount
        guard significantCount <= 38 else { return nil }

        let adjustedExponent = integerDigits.count - 1 - leadingZeroCount + literalExponent
        let coefficient = String(decoding: digits[leadingZeroCount..<significantEnd], as: UTF8.self)
        return "\(negative ? "-" : "+")\(coefficient)e\(adjustedExponent)"
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte)
    }
}

public struct Intake: Sendable, Hashable {
    /// Lowercase UUID.
    public var id: String
    public var category: String
    public var occurredAt: Date
    public var timeZoneIdentifier: String
    public var meal: String?
    public var note: String?
    public var lifecycle: IntakeLifecycle
    /// Revision numbers start at 1 and grow by one per edit.
    public var currentRevision: Int

    public init(
        id: String,
        category: String,
        occurredAt: Date,
        timeZoneIdentifier: String,
        meal: String? = nil,
        note: String? = nil,
        lifecycle: IntakeLifecycle = .active,
        currentRevision: Int = 1
    ) {
        self.id = id
        self.category = category
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.meal = meal
        self.note = note
        self.lifecycle = lifecycle
        self.currentRevision = currentRevision
    }
}

public struct IntakeComponent: Sendable, Hashable {
    public var componentID: String
    public var name: String
    /// Exact decimal amount; stored as decimal text.
    public var amount: Decimal
    public var unit: MeasureUnit
    /// The share of this drink that is water, 0 to 100. Nil means "use the drink type's preset", and
    /// a food never sets it. Stored only when the person sets it, so an older row reads as nil.
    public var hydrationPercent: Decimal?

    /// The water share a drink uses when it sets none: 90 percent, a typical soft drink. Today's total and
    /// the Health write both read it, so they agree.
    public static let defaultDrinkHydrationPercent: Decimal = 90

    public init(
        componentID: String, name: String, amount: Decimal, unit: MeasureUnit,
        hydrationPercent: Decimal? = nil
    ) {
        self.componentID = componentID
        self.name = name
        self.amount = amount
        self.unit = unit
        self.hydrationPercent = hydrationPercent
    }
}

public struct IntakeRevision: Sendable, Hashable {
    public var intakeID: String
    public var number: Int
    public var components: [IntakeComponent]
    public var productSnapshotID: String?
    public var changeReason: String
    public var createdAt: Date
    /// The instant this revision says the entry was eaten, with the zone that goes with it.
    ///
    /// The entry's own `Intake.occurredAt` moves when the time is corrected, so a revision that is still
    /// queued cannot read its own instant back out of it: rebuilding a revision 1 that is waiting for a
    /// delivery would name the corrected time, and the retry would reach the receiver under the revision's
    /// own `operation_id` with a different payload — a conflict rather than the duplicate it is. Each
    /// revision therefore carries the time it was written with, and a delivery rebuilds the revision from
    /// these.
    ///
    /// Nil means "the entry's current time". Reads are nil-tolerant rather than requiring a value, because a
    /// row written before this column existed carries none: the V4→V5 migration fills those rows in from the
    /// intake (which was exact for every revision, since V4 could not correct a time), so nil is now the
    /// reading of a row nothing ever wrote rather than the normal case.
    public var occurredAt: Date?
    /// The zone `occurredAt` is a wall clock in. Read with `occurredAt`: nil here means the entry's own.
    public var timeZoneIdentifier: String?

    public init(
        intakeID: String,
        number: Int,
        components: [IntakeComponent],
        productSnapshotID: String?,
        changeReason: String,
        createdAt: Date,
        occurredAt: Date? = nil,
        timeZoneIdentifier: String? = nil
    ) {
        self.intakeID = intakeID
        self.number = number
        self.components = components
        self.productSnapshotID = productSnapshotID
        self.changeReason = changeReason
        self.createdAt = createdAt
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
    }
}

/// An immutable product snapshot. Changing a product means a new snapshot id; old revisions keep theirs.
public struct ProductDefinition: Sendable, Hashable {
    public var snapshotID: String
    public var productID: String
    public var name: String
    public var brand: String?
    public var barcode: String?
    public var labelBasis: String
    public var catalogOrigin: String
    public var catalogVersion: String
    /// What kind of product this is: a food, a drink or a supplement. It belongs to the product rather
    /// than to the entry, and it is what tells a coverage line that a product stating no fiber is a
    /// supplement doing what a supplement does rather than a gap in the day.
    ///
    /// `.food` is the reading for a snapshot written before this column existed, because the app had no
    /// notion of a supplement then: every product it recorded was recorded as the food it stood for.
    public var kind: ProductKind
    /// The nutrient values this product states, on the basis `labelBasis` names. A nutrient the
    /// product does not state is absent, which reads as unknown and never as zero; a known zero is
    /// stored as zero. Empty when the product carries no values.
    ///
    /// The values are the product's own, not the component's: they are not scaled to how much of the
    /// product an intake records. A reader that needs the amount for one component scales them with
    /// `labelBasis` itself.
    public var nutrients: [String: NutrientValue]

    /// The printed names of the rows whose key is a slug of the label's own wording, so a screen can
    /// show the words the label used (`dha` reads `DHA`, never the `Dha` a slug spells back out). The
    /// key is the same key `nutrients` stores the value under, so a reader looks the name up by the
    /// key it already has. A key with no entry is shown under the name spelled out from its slug.
    public var nutrientDisplayNames: [String: String]

    public init(
        snapshotID: String,
        productID: String,
        name: String,
        brand: String? = nil,
        barcode: String? = nil,
        labelBasis: String,
        catalogOrigin: String,
        catalogVersion: String,
        kind: ProductKind = .food,
        nutrients: [String: NutrientValue] = [:],
        nutrientDisplayNames: [String: String] = [:]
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
        self.nutrients = nutrients
        self.nutrientDisplayNames = nutrientDisplayNames
    }

    /// The value for one nutrient; a nutrient this product does not state is unknown, never zero.
    public func value(for nutrient: String) -> NutrientValue {
        nutrients[nutrient] ?? .unknown
    }

    /// This snapshot with the given values in place of its own. Every other field is kept, so a caller
    /// can ask whether two snapshots of one product differ only in what they record.
    public func withNutrients(_ values: [String: NutrientValue]) -> ProductDefinition {
        var copy = self
        copy.nutrients = values
        return copy
    }

    /// This snapshot with its stated values and their printed names cleared: what two snapshots under
    /// one id have to agree on, whether or not either of them states any values. A document carries a
    /// product's identity and origin, not what it states, so comparing identity alone is what lets a
    /// restore fill values into a snapshot the store already knew.
    public var identity: ProductDefinition {
        var copy = self
        copy.nutrients = [:]
        copy.nutrientDisplayNames = [:]
        return copy
    }

    /// The name a key is shown under: the words the label printed for it when the snapshot carries
    /// them, otherwise nil so the reader falls back to the name the key spells out.
    public func displayName(for nutrient: String) -> String? {
        nutrientDisplayNames[nutrient]
    }
}

public struct DestinationProjection: Sendable, Hashable {
    public var intakeID: String
    public var revision: Int
    public var destination: JournalDestination
    public var desiredAction: OutboxKind
    public var state: DestinationState
    /// False once a later revision or a delete supersedes this projection.
    public var isCurrent: Bool

    public init(
        intakeID: String,
        revision: Int,
        destination: JournalDestination,
        desiredAction: OutboxKind,
        state: DestinationState,
        isCurrent: Bool
    ) {
        self.intakeID = intakeID
        self.revision = revision
        self.destination = destination
        self.desiredAction = desiredAction
        self.state = state
        self.isCurrent = isCurrent
    }
}

public struct OutboxOperation: Sendable, Hashable {
    /// Lowercase UUID; the idempotency key of the operation.
    public var operationID: String
    public var kind: OutboxKind
    public var intakeID: String
    public var revision: Int
    public var destination: JournalDestination
    public var payloadHash: String
    public var attempts: Int
    public var nextAttemptAt: Date?
    public var acknowledgedAt: Date?

    public init(
        operationID: String,
        kind: OutboxKind,
        intakeID: String,
        revision: Int,
        destination: JournalDestination,
        payloadHash: String,
        attempts: Int = 0,
        nextAttemptAt: Date? = nil,
        acknowledgedAt: Date? = nil
    ) {
        self.operationID = operationID
        self.kind = kind
        self.intakeID = intakeID
        self.revision = revision
        self.destination = destination
        self.payloadHash = payloadHash
        self.attempts = attempts
        self.nextAttemptAt = nextAttemptAt
        self.acknowledgedAt = acknowledgedAt
    }
}

/// The Library choice an entry was logged with. A separate protocol, so stores that predate it need not change.
/// An entry with no row here is saved to Library > Products, as every entry was before the choice existed.
public protocol JournalLibraryExclusions: AnyObject, Sendable {
    /// Records that the entry was logged with "Save to Library" off.
    func keepOutOfLibrary(intakeID: String) throws
    /// The entries whose product is kept out of Library > Products.
    func intakeIDsNotSavedToLibrary() throws -> Set<String>
}

/// The favorites starred from an entry kept out of Library. A separate protocol, so stores that predate it need not
/// change. A favorite with no row here repeats into Library, as every favorite did before the choice existed (#414).
public protocol JournalFavoriteExclusions: AnyObject, Sendable {
    /// Records that the favorite repeats with "Save to Library" off. Written before the favorite is saved.
    func keepFavoriteOutOfLibrary(favoriteID: String) throws
    /// The favorites that repeat with their product kept out of Library > Products.
    func favoriteIDsNotSavedToLibrary() throws -> Set<String>
}

/// The unit one component of an entry was logged in, when that unit is a spoon, a cup or fluid ounces and the
/// amount is stored in milliliters. The stored amount is the same quantity either way.
public struct JournalLoggedUnit: Sendable, Hashable {
    public var intakeID: String
    public var componentID: String
    public var unit: MeasureUnit

    public init(intakeID: String, componentID: String, unit: MeasureUnit) {
        self.intakeID = intakeID
        self.componentID = componentID
        self.unit = unit
    }
}

/// The units entries were logged in. A separate protocol, so stores that predate it need not change. A component
/// with no entry here reads in the unit its amount is stored in.
public protocol JournalLoggedUnits: AnyObject, Sendable {
    /// Records the unit a component was logged in, under the id of the entry or of the favorite made from it.
    /// Written before the entry; a row whose entry never saved is harmless, because ids are random and every
    /// restore and erase clears the rows.
    func recordLoggedUnit(_ loggedUnit: JournalLoggedUnit) throws
    /// Every recorded unit.
    func loggedUnits() throws -> [JournalLoggedUnit]
    /// Forgets the unit a component was logged in, for when its amount is replaced by one typed in another unit.
    func removeLoggedUnit(intakeID: String, componentID: String) throws
}

public protocol JournalStore: AnyObject, Sendable {
    /// When true, the next write inserts its rows and then fails before committing.
    var failNextSaveForTesting: Bool { get set }

    /// Writes intake, revision 1, product snapshot, projections and outbox operations in one save.
    @discardableResult
    func create(
        _ intake: Intake, components: [IntakeComponent], product: ProductDefinition?, now: Date
    ) throws -> IntakeRevision
    /// Writes revision n+1 and supersedes the previous projections, in one save.
    ///
    /// `occurredAt`, with the `timeZoneIdentifier` that goes with it, corrects when the entry was
    /// eaten: the new revision carries the corrected time and the intake's own row moves with it in
    /// the same save. **It is a new revision, never an update to a delivered one** — the encoder
    /// digests `occurred_at` per (intake, revision), so a time changed in place would leave a
    /// delivered revision describing an instant that is no longer true. Every earlier revision is
    /// kept, the superseded projections are not updated, and the queued upsert payload hash covers
    /// the timestamp. Leaving both nil corrects the amounts only and leaves the time as it was.
    @discardableResult
    func edit(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?
    ) throws -> IntakeRevision
    /// Edits an entry as `edit` does, and in the same commit removes the logged units of the components named in
    /// `unitRemovals`. A commit that fails removes nothing, so the units stay exactly as they were.
    @discardableResult
    func editRemovingUnits(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?, unitRemovals: [String]
    ) throws -> IntakeRevision
    /// As `edit`, refused with `staleRevision` unless the entry is still at `expectedRevision`, the revision the
    /// caller read, so a newer revision the person never saw is not overwritten.
    @discardableResult
    func edit(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?, expectedRevision: Int
    ) throws -> IntakeRevision
    /// As `editRemovingUnits`, refused with `staleRevision` unless the entry is still at `expectedRevision`.
    @discardableResult
    func editRemovingUnits(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?, unitRemovals: [String], expectedRevision: Int
    ) throws -> IntakeRevision
    /// Marks the intake deleted and queues delete operations at the current revision, in one save.
    func delete(intakeID: String, now: Date) throws
    /// As `delete`, and returns the delete's place in the store's commit order.
    func deleteSequenced(intakeID: String, now: Date) throws -> UInt64
    /// As `create`, and returns the write's place in the store's commit order.
    func createSequenced(
        _ intake: Intake, components: [IntakeComponent], product: ProductDefinition?, now: Date
    ) throws -> (IntakeRevision, UInt64)
    /// The place of the latest delete or water quick-add in the store's commit order. Both advance it, so a
    /// water offer and a delete offer can be compared to tell which came last.
    var deleteSequence: UInt64 { get }
    /// Takes back a delete inside the Undo window: withdraws its queued delete operations and restores the
    /// intake and its projections as they were. Refused once a delete has reached a destination.
    func undoDelete(intakeID: String) throws

    func activeIntakes() throws -> [Intake]
    func revisions(of intakeID: String) throws -> [IntakeRevision]
    func projections(of intakeID: String) throws -> [DestinationProjection]
    func pendingOutbox() throws -> [OutboxOperation]
    func product(snapshotID: String) throws -> ProductDefinition?
    /// Reads the active intakes through a context created off the calling executor.
    func activeIntakesFromBackground() async throws -> [Intake]
    /// Releases the store; a new instance can reopen the same file.
    func close()
}

/// A store that holds a delete back for its Undo window. A separate protocol, so a stand-in that never holds
/// one need not change; a worker that is not given one treats an upsert whose intake is gone as superseded.
public protocol JournalDeleteHold: AnyObject, Sendable {
    /// The intake's delivery state, read in one step so an Undo cannot land between two reads (#1309).
    func deliveryState(intakeID: String) throws -> IntakeDeliveryState
}

/// What a delivery pass sees for an intake: active, hidden by a delete still in its Undo window, or gone (#1309).
public enum IntakeDeliveryState: Equatable, Sendable {
    /// The intake is active, so its upsert is written.
    case active
    /// The intake is hidden by an unacknowledged delete that is still inside its Undo window, which ends at `until`.
    case held(until: Date)
    /// The intake has no active entry and no held delete.
    case gone
}

/// How long a delete can still be taken back. A delete reaches Apple Health and the relay only after it.
public enum JournalUndo {
    public static let deleteWindow: TimeInterval = 10
}

extension JournalStore {
    /// Stores that do not track commit order report zero, so no delete can be ordered after an offer.
    public func deleteSequenced(intakeID: String, now: Date) throws -> UInt64 {
        try delete(intakeID: intakeID, now: now)
        return 0
    }

    public var deleteSequence: UInt64 { 0 }

    public func createSequenced(
        _ intake: Intake, components: [IntakeComponent], product: ProductDefinition?, now: Date
    ) throws -> (IntakeRevision, UInt64) {
        (try create(intake, components: components, product: product, now: now), 0)
    }

    /// Stores without undo support refuse it rather than restoring an entry in the app alone.
    public func undoDelete(intakeID: String) throws {
        throw JournalError.undoUnavailable(intakeID)
    }

    /// The revision check for a store without its own: it reads the current revision, refuses a stale edit,
    /// then edits. The check and the write are separate calls here, so a store that can make them one commit
    /// (`SwiftDataJournalStore`) implements the requirement itself.
    @discardableResult
    public func edit(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?, expectedRevision: Int
    ) throws -> IntakeRevision {
        try refuseStaleRevision(intakeID: intakeID, expectedRevision: expectedRevision)
        return try edit(
            intakeID: intakeID, components: components, product: product, changeReason: changeReason, now: now,
            occurredAt: occurredAt, timeZoneIdentifier: timeZoneIdentifier)
    }

    @discardableResult
    public func editRemovingUnits(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date, occurredAt: Date?, timeZoneIdentifier: String?, unitRemovals: [String], expectedRevision: Int
    ) throws -> IntakeRevision {
        try refuseStaleRevision(intakeID: intakeID, expectedRevision: expectedRevision)
        return try editRemovingUnits(
            intakeID: intakeID, components: components, product: product, changeReason: changeReason, now: now,
            occurredAt: occurredAt, timeZoneIdentifier: timeZoneIdentifier, unitRemovals: unitRemovals)
    }

    /// Throws `staleRevision` when the entry's latest revision is not `expectedRevision`. An entry with no
    /// revisions is left to the edit, which refuses it as unknown.
    private func refuseStaleRevision(intakeID: String, expectedRevision: Int) throws {
        if let current = try revisions(of: intakeID).last?.number, current != expectedRevision {
            throw JournalError.staleRevision(intakeID)
        }
    }

    /// Corrects the amounts only and leaves the entry's time as it was.
    @discardableResult
    public func edit(
        intakeID: String, components: [IntakeComponent], product: ProductDefinition?, changeReason: String,
        now: Date
    ) throws -> IntakeRevision {
        try edit(
            intakeID: intakeID, components: components, product: product, changeReason: changeReason, now: now,
            occurredAt: nil, timeZoneIdentifier: nil)
    }
}

/// Changes the meal of an existing entry. A separate protocol rather than a requirement of `JournalStore`, so
/// the stores and test doubles that only read or create entries keep their shape.
public protocol JournalMealEditing: AnyObject, Sendable {
    /// Writes one new revision with the reason "Meal changed" and moves the intake's own meal in the same save.
    /// The new revision keeps the previous revision's components and product snapshot, and the earlier
    /// projections are superseded, so the new revision queues its work like any edit.
    ///
    /// A nil meal clears it. When the meal is already the one given, nothing is written and nil is returned.
    @discardableResult
    func changeMeal(intakeID: String, meal: String?, now: Date) throws -> IntakeRevision?
}

/// One intake with the whole revision history an import writes, exactly as the export carried it: the
/// ids, the timestamps, the revision numbers and the product snapshot ids are the file's, not new ones.
/// A restore must not renumber anything or move an entry onto another instant.
public struct JournalRestoreEntry: Sendable, Hashable {
    public var intake: Intake
    /// Every revision of the intake, numbered from 1 with no gaps, in order.
    public var revisions: [IntakeRevision]

    public init(intake: Intake, revisions: [IntakeRevision]) {
        self.intake = intake
        self.revisions = revisions
    }
}

/// Everything one import writes to a journal store, already checked. The importer builds the whole plan
/// before it writes any of it, so a file it refuses leaves the store untouched.
public struct JournalRestorePlan: Sendable {
    /// Active intakes with all their revisions.
    public var entries: [JournalRestoreEntry]
    /// Deleted intakes, written back as tombstones so a later export retracts them again.
    public var tombstones: [Intake]
    /// The product snapshots the entries and favorites refer to, so a restore needs no catalog lookup.
    public var products: [ProductDefinition]
    /// Favorites, which the importer writes through the favorites store rather than this one.
    public var favorites: [FavoriteTemplate]
    /// Saved meals, in the file's order, which the importer writes through the saved meals store.
    public var savedMeals: [JournalSavedMeal]
    /// Intakes restored with their product kept out of Library > Products. Written in the same save as the entries.
    public var keptOutOfLibrary: [String]
    /// The favorites restored with their product kept out of Library, from version 10. Written in the same save as the
    /// favorites' exclusions; only favorites this plan restores are written.
    public var keptFavoriteIDs: [String]
    /// The units restored entries were logged in, from version 6. Written in the same save as the entries.
    public var loggedUnits: [JournalLoggedUnit]
    /// The daily goals, from version 8. Written only for a nutrient with no goal on the device, never over one.
    public var goals: [NutrientGoal]
    /// The medications the file carries, from version 9, in the file's order. Written only when the device holds no
    /// medication with the same identifier or name, never over one.
    public var medications: [Medication]
    /// The doses the file carries, from version 9, in the file's order. Each belongs to a medication in the file.
    public var medicationDoses: [MedicationDose]
    /// The recipes the file carries, from version 11: each recipe's versions, oldest first. Written only when the
    /// recipe store does not know the recipe.
    public var recipes: [[RecipeVersion]]

    public init(
        entries: [JournalRestoreEntry], tombstones: [Intake],
        products: [ProductDefinition], favorites: [FavoriteTemplate], savedMeals: [JournalSavedMeal] = [],
        keptOutOfLibrary: [String] = [], keptFavoriteIDs: [String] = [], loggedUnits: [JournalLoggedUnit] = [],
        goals: [NutrientGoal] = [], medications: [Medication] = [], medicationDoses: [MedicationDose] = [],
        recipes: [[RecipeVersion]] = []
    ) {
        self.entries = entries
        self.tombstones = tombstones
        self.products = products
        self.favorites = favorites
        self.savedMeals = savedMeals
        self.keptOutOfLibrary = keptOutOfLibrary
        self.keptFavoriteIDs = keptFavoriteIDs
        self.loggedUnits = loggedUnits
        self.goals = goals
        self.medications = medications
        self.medicationDoses = medicationDoses
        self.recipes = recipes
    }
}

/// What one restore wrote for one intake, so an undo can tell its own rows from a later one.
///
/// Between the restore and a step that follows it, another write may reach the same journal. The undo has to
/// be able to tell, so the receipt says which entry, which lifecycle, how far along it was and exactly which
/// revision numbers were written: enough to remove those rows, and to notice when an entry no longer looks
/// the way the restore left it.
public struct JournalRestoredIntake: Sendable, Equatable {
    public var intakeID: String
    /// `active` for a live entry, `deleted` for a tombstone: how the restore left it.
    public var lifecycle: IntakeLifecycle
    /// The revision number the intake's row was left at.
    public var currentRevision: Int
    /// Every revision number written for it. A tombstone has none.
    public var revisionNumbers: [Int]

    public init(intakeID: String, lifecycle: IntakeLifecycle, currentRevision: Int, revisionNumbers: [Int]) {
        self.intakeID = intakeID
        self.lifecycle = lifecycle
        self.currentRevision = currentRevision
        self.revisionNumbers = revisionNumbers
    }
}

/// What one restore actually inserted, so it can be taken back out when a later step of the same import
/// fails. The journal held no intakes before the restore, which the store checks in the same transaction,
/// so the rows named here are everything the restore added and undoing them leaves the store as it was.
public struct JournalRestoreReceipt: Sendable, Equatable {
    /// The intakes written, live and deleted alike, with the rows each one owns.
    public var intakes: [JournalRestoredIntake]
    /// Product snapshots this restore created a row for. A snapshot the store already had is not listed:
    /// undoing must leave it, and the nutrient values it holds, alone.
    public var insertedProductSnapshotIDs: [String]
    /// The owners (favorites and saved-meal items) whose logged-unit rows this restore wrote, so undoing it can
    /// remove them again.
    public var loggedUnitOwnerIDs: [String]

    public init(
        intakes: [JournalRestoredIntake], insertedProductSnapshotIDs: [String], loggedUnitOwnerIDs: [String] = []
    ) {
        self.intakes = intakes
        self.insertedProductSnapshotIDs = insertedProductSnapshotIDs
        self.loggedUnitOwnerIDs = loggedUnitOwnerIDs
    }
}

/// A journal store that remembers, across a relaunch, that a restore of one file wrote its journal and had not
/// yet written that file's favorites (#118).
///
/// The journal, the saved meals and the favorites are separate writes in separate stores, and the in-process undo
/// between them does not survive the app being stopped. The flag is what lets the same file, imported again, finish
/// the saved meals and the favorites instead of being refused because the journal is no longer empty. It holds only
/// a digest of the file.
public protocol JournalRestoreProgress: AnyObject, Sendable {
    /// Records that a restore of the file with this digest is about to write the journal.
    func markRestoreInProgress(fileDigest: String) throws
    /// The digest recorded by a restore that has not finished, or nil when none is in progress.
    func restoreInProgressDigest() throws -> String?
    /// Forgets the restore in progress.
    func clearRestoreInProgress() throws
}

/// A journal store the importer can write into in one save. This is deliberately not part of
/// `JournalStore`: a restore is not a create, an edit or a delete, and it must not change what those do.
///
/// An import writes no projection and no outbox operation. A restored entry is history the destinations
/// have already been sent once, so queueing it again would deliver yesterday's breakfast a second time
/// just because a phone was replaced.
public protocol JournalRestoreTarget: AnyObject, Sendable {
    /// Writes the whole plan in one save, keeping every id, timestamp and revision number, and reports what
    /// it inserted.
    ///
    /// A store that already holds an intake row, live or deleted, is refused with
    /// `JournalImportError.notEmpty` from inside this same transaction: the check and the inserts share one
    /// write lock, so a write that lands in between cannot turn an empty-only restore into a merge. Any
    /// other failure rolls the save back, so the store is left exactly as it was.
    func restore(_ plan: JournalRestorePlan) throws -> JournalRestoreReceipt
    /// Removes the rows a restore inserted, for the case where the step after it failed.
    ///
    /// Rows the store held before the restore are not touched, and neither are rows written since: an intake
    /// edited or deleted after the restore is left alone, and the undo throws `JournalImportError.corrupt`
    /// rather than throw that work away to make the journal look empty. Product rows are removed only for the
    /// snapshots this restore created, which nothing else writes.
    func undoRestore(_ receipt: JournalRestoreReceipt) throws
}

/// What a delivery worker needs from the journal beyond recording: reading the queue and recording
/// what happened to one operation.
///
/// This is a refinement of `JournalStore` rather than part of it on purpose. Reading the journal is
/// something every implementation can do; recording a delivery is something only a store that owns the
/// outbox can do, and a read-only stand-in (an export source, a view model's test double) should not
/// have to invent it. `SwiftDataJournalStore` is the implementation the app and the worker use.
public protocol JournalOutboxDelivery: JournalStore {
    /// Records that a worker delivered one operation: `acknowledgedAt` is stamped and the projection
    /// for that revision and destination becomes `succeeded`. An acknowledged operation is never
    /// offered again by `pendingOutbox()`.
    ///
    /// Acknowledging an operation that is already acknowledged is not an error: a worker that crashed
    /// after writing but before recording the delivery will deliver again, and that second delivery
    /// has to be recordable rather than refused.
    func acknowledge(operationID: String, at date: Date) throws
    /// Records one delivery attempt that did not succeed. `attempts` grows by one and the operation
    /// becomes due again at `retryAt`, which is nil when nothing should retry it on its own. A
    /// failure only a person can fix is recorded with `needsAttention`, which puts the projection in
    /// `needsAttention` so the app can show it instead of the worker retrying it forever.
    func recordFailure(operationID: String, retryAt: Date?, needsAttention: Bool) throws
    /// The pending operations whose current projection is `needsAttention`, which a delivery worker
    /// must leave alone: they are suspended until someone calls `rearmDelivery(operationID:)`.
    ///
    /// A suspension is not visible from the operation alone — its `nextAttemptAt` is nil, which is
    /// exactly what "do not retry" looks like and exactly what "due now" also looks like — so the
    /// worker has to ask.
    func suspendedOperationIDs() throws -> Set<String>
    /// Clears the suspension, making the operation due again. Deliberately explicit: re-arming after a
    /// person has resolved the denial is their decision, not a scheduled run's.
    func rearmDelivery(operationID: String) throws
}

/// The kind of drink an entry is, used only to prefill its water share when it is logged. The share is
/// stored on the component, so no drink type is stored. Presets are typical values, editable per entry.
public enum DrinkType: String, CaseIterable, Sendable {
    case water, tea, coffee, soda, sportsDrink, juice, milk, sparklingWater, energyDrink, smoothie

    public var displayName: String {
        switch self {
        case .water: "Water"
        case .tea: "Tea"
        case .coffee: "Coffee"
        case .soda: "Soda"
        case .sportsDrink: "Sports drink"
        case .juice: "Juice"
        case .milk: "Milk"
        case .sparklingWater: "Sparkling water"
        case .energyDrink: "Energy drink"
        case .smoothie: "Smoothie"
        }
    }

    /// The water share this type prefills, as a percentage from 0 to 100.
    public var hydrationPercent: Decimal {
        switch self {
        case .water: 100
        case .tea: 99
        case .coffee: 98
        case .soda: 90
        case .sportsDrink: 92
        case .juice: 88
        case .milk: 87
        case .sparklingWater: 100
        case .energyDrink: 89
        case .smoothie: 85
        }
    }
}

/// A store that can read a product whose nutrient payload does not decode, as its readable fields with no
/// nutrients. Reads through `JournalStore.product(snapshotID:)` still throw for such a row; this is for the
/// callers that must not be stranded by it (export, the entry screen, recipe logging).
public protocol JournalDamagedProductReading: JournalStore {
    func productAllowingDamage(snapshotID: String) throws -> (product: ProductDefinition, nutrientsDamaged: Bool)?
}

extension JournalStore {
    /// The product with its readable fields, and whether its nutrients could not be read. A store without the
    /// tolerant read answers as `product(snapshotID:)` does.
    public func readProduct(snapshotID: String) throws -> (product: ProductDefinition, nutrientsDamaged: Bool)? {
        if let tolerant = self as? JournalDamagedProductReading {
            return try tolerant.productAllowingDamage(snapshotID: snapshotID)
        }
        return try product(snapshotID: snapshotID).map { ($0, false) }
    }
}
