import Combine
import Foundation
import NutritionJournal

/// Settings owns presentation only; the existing models retain every store operation.
@MainActor
public final class AppSettingsViewModel: ObservableObject {
    public let connections: ConnectionsPrivacyViewModel
    public let goals: GoalsViewModel?
    /// The daily reminder's controller. Nil where no reminder is wired, so the row is simply not shown.
    public let reminders: ReminderController?
    /// The account, when this build can sign in. Nil in a build without the project settings, which shows no
    /// account section at all.
    public let account: AccountViewModel?
    public let versionText: String
    private var observations: Set<AnyCancellable> = []

    public init(
        connections: ConnectionsPrivacyViewModel, goals: GoalsViewModel? = nil,
        reminders: ReminderController? = nil,
        account: AccountViewModel? = nil,
        version: String? = nil, build: String? = nil, bundle: Bundle = .main
    ) {
        self.connections = connections
        self.goals = goals
        self.reminders = reminders
        self.account = account
        let version = version ?? bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = build ?? bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
        self.versionText = "\(version) (\(build))"
        connections.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &observations)
        goals?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &observations)
        reminders?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &observations)
        reminders?.customReminders?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &observations)
        account?.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &observations)
    }

    public func load() { goals?.load() }

    private var goalsSetCount: Int { goals?.rows.filter { $0.targetText != nil }.count ?? 0 }

    public var goalsSetText: String {
        let count = goalsSetCount
        return count == 0 ? "None set" : "\(count) set"
    }

    /// The lines of the goals card: the stored energy goal (nil or zero counts as not set) and the saved weight plan.
    var goalsSummary: SettingsGoalsSummary {
        let energy = goals?.storedEnergyGoal
        let plan = (try? goals?.weightPlanStore?.weightPlan()) ?? nil
        return SettingsGoalsSummary(
            energyGoal: energy?.target, energyUnit: energy?.unit ?? .kcal, goalsSetText: goalsSetText,
            anyGoalSet: goalsSetCount > 0,
            plan: plan, unitSystem: unitSystem)
    }

    public var unitSystem: UnitSystem {
        get { connections.unitSystem }
        set { connections.unitSystem = newValue }
    }

    public var quickWaterText: String {
        get { connections.quickWaterText }
        set { connections.quickWaterText = newValue }
    }

    @discardableResult
    public func commitQuickWater() -> Bool { connections.saveQuickWaterAmount() }
    public var quickWaterHelper: String { connections.quickWaterEquivalenceText }
    public var quickWaterError: String? { connections.quickWaterError }
    public let privacyStatement = "Your journal stays on this device. Lookups, sign-in, sharing and a connected receiver send only what Privacy describes."
    public let openFoodFactsAttribution = "Open Food Facts — database available under the Open Database License (ODbL)."
    public let usdaAttribution = "USDA FoodData Central — public domain data from the U.S. Department of Agriculture."

}
