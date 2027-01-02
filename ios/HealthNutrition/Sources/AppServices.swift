import Combine
import Foundation
import NutritionJournal
import NutritionProviders
import NutritionUI
import Network

/// The stores and view models the app runs on.
///
/// The journal store holds a write lock per instance, so the app creates exactly one store per
/// database file and keeps it for its whole lifetime (see `docs/journal-store.md`). Favorites
/// live in a second file next to the journal file, recipes in a third, and the daily nutrient
/// targets in a fourth.
@MainActor
final class AppServices {
    let journalStore: SwiftDataJournalStore
    let favoritesStore: SwiftDataFavoritesStore
    /// Personal recipes, in their own file. Never shared or synced.
    let recipeStore: SwiftDataRecipeStore
    /// The daily nutrient targets, in their own file. Goals are data, not settings, so they are
    /// stored beside the journal and erased with it.
    let goalStore: SwiftDataGoalStore
    /// The medication log, in its own file, erased last with everything else. Its screens stay hidden until the
    /// person turns the Medication log switch on in Settings.
    let medicationStore: SwiftDataMedicationStore

    let today: TodayViewModel
    let journal: JournalViewModel
    let library: LibraryViewModel
    /// The supplement list, linked from the Library. Its times live in the defaults domain and are erased
    /// with everything else; the items themselves are favorites.
    let supplementStack: SupplementStackViewModel
    /// The Connections and privacy screen. It reads the same stores and, for its "Erase all data"
    /// action, holds all four as erasers, so one action empties every file the app keeps.
    let connections: ConnectionsPrivacyViewModel
    /// The relay receiver's connection. No screen shows it yet.
    let relayConnectionModel: RelayConnectionViewModel
    /// The Daily goals screen, reached from the Library screen's Connections section.
    let goals: GoalsViewModel
    /// The Medication log screens, reached from the Library while its Settings switch is on.
    let medicationLog: MedicationLogViewModel
    /// Saved meals, saved from the Journal and logged from Search foods. Kept in the defaults domain and
    /// erased with everything else.
    let savedMeals: SavedMealsModel
    /// The first-day checklist on Today. It reads the journal and the goals, and the display settings
    /// for the units step; the app shell loads it.
    let firstDayChecklist: FirstDayChecklistModel
    /// Barcode lookups in Add intake. One client for the app's lifetime, so its rolling rate-limit
    /// window is shared and never reset by opening the form again.
    let barcodeLookup: BarcodeProductLookup
    /// Delivers queued journal revisions to HealthKit.
    ///
    /// Built and driven in every build. The store below queues `.healthKit` work for it, and nothing is
    /// written until the person connects Apple Health in Settings (see `docs/healthkit-writer.md`).
    let healthKitDelivery: HealthKitDeliveryWorker
    /// Sends to the person's relay receiver, once they have connected one.
    let relayDelivery: RelayDeliveryRunner
    /// The one driver of that worker: the automatic runs, the authorization request and the queue's
    /// counts. One instance for the app's lifetime, because two drivers over one worker would each
    /// start a pass for the same queued operation.
    let healthKitDeliveryStatus: HealthKitDeliveryStatus
    /// The Apple Health row in Settings, backed by the driver above.
    let appleHealth: AppleHealthConnectionViewModel
    /// Today's steps, active energy and weight, read from Apple Health once the person allows it.
    let bodyActivity: BodyActivityViewModel
    /// The display settings, shared by every screen that offers or shows units. One instance for the
    /// app's lifetime, so a unit system changed on the settings screen is the one the Today screen
    /// reads on the next reload rather than one screen's private copy.
    let displayPreferences: UserDefaultsDisplayPreferences
    /// The optional daily reminder. It reads its setting from `displayPreferences` and asks the system
    /// through the scheduler it was built with. The app shell syncs it at launch and when it becomes active.
    let reminders: ReminderController
    /// The account, shown in Settings. Nil in a build without the project settings (an unsigned, CI or self
    /// build): then there is no account section and no account call is ever made.
    let account: AccountViewModel?
    /// The community catalog client, shared by the account, the barcode lookup and label uploads. Nil in the
    /// same builds as `account`, and then no catalog call is made.
    let community: CommunityClient?
    let productService: (any CommunityProductServicing)?
    /// Name search for Search foods over USDA and Open Food Facts. Nil in builds that make no network calls at all.
    var productNameSearch: (any ProductNameSearching)? = nil
    /// Cup, tablespoon and teaspoon weights a picked USDA food lists. Nil when the build has no USDA key.
    var householdPortions: (any HouseholdPortionLookup)? = nil
    let productSharing: ProductShareCoordinator?
    private var connectivityMonitor: NWPathMonitor?
    /// Keeps the supplement list in step with the journal: the app's reloads reread it while the list is on
    /// screen, and an erase or a restore drops what it read whether or not it is. A list out of view reads
    /// everything when it next appears.
    private var supplementStackRefresh: [AnyCancellable] = []
    /// Reads the saved meals again after a journal restore, which can now write them.
    private var savedMealsRestoreRefresh: AnyCancellable?
    /// Reads the medication log again after an erase or a restore, so no screen shows a dose the erase removed.
    private var medicationLogRefresh: AnyCancellable?

    deinit { connectivityMonitor?.cancel() }

    private init(
        journalStore: SwiftDataJournalStore, favoritesStore: SwiftDataFavoritesStore,
        recipeStore: SwiftDataRecipeStore, goalStore: SwiftDataGoalStore,
        medicationStore: SwiftDataMedicationStore,
        displayPreferences: UserDefaultsDisplayPreferences = UserDefaultsDisplayPreferences(),
        reminderScheduler: ReminderScheduling,
        productService: (any CommunityProductServicing)? = nil,
        accountServiceOverride: CommunityAccountServicing? = nil,
        widgetSnapshotEraser: WidgetSnapshotEraser,
        relayConnectionStore: any RelayConnectionStore
    ) {
        self.displayPreferences = displayPreferences
        let community = Self.makeCommunity()
        let products: (any CommunityProductServicing)? = productService ?? community
        self.productService = products
        let productSharing = products.map { ProductShareCoordinator(store: journalStore, service: $0) }
        self.productSharing = productSharing
        let accountService: CommunityAccountServicing?
        if let accountServiceOverride = accountServiceOverride {
            accountService = accountServiceOverride
        } else {
            accountService = community
        }
        let account = accountService.map { AccountViewModel(service: $0, preferences: displayPreferences,
            productService: products, productSharing: productSharing) }
        self.community = community
        self.account = account
        let reminderErasures = ReminderErasures()
        let reminderController = ReminderController(
            preferences: displayPreferences, scheduler: reminderScheduler, erasures: reminderErasures)
        self.reminders = reminderController
        self.journalStore = journalStore
        self.favoritesStore = favoritesStore
        self.recipeStore = recipeStore
        self.goalStore = goalStore
        self.medicationStore = medicationStore
        // Today's coverage reads the nutrient values each entry's product snapshot carries, so a
        // logged recipe or a looked-up product contributes what it states. An entry typed by hand has
        // no snapshot and stays unknown, never zero.
        let todayForLimits = TodayViewModel(
            store: journalStore, goals: goalStore, lookup: SnapshotNutrientFacts(), preferences: displayPreferences)
        today = todayForLimits
        let journalModel = JournalViewModel(
            store: journalStore, goals: goalStore, lookup: SnapshotNutrientFacts(), preferences: displayPreferences)
        journal = journalModel
        library = LibraryViewModel(store: journalStore, favorites: favoritesStore, productStore: journalStore,
            productSharing: CustomProductSharingModel(store: journalStore, coordinator: productSharing, service: products),
            preferences: displayPreferences)
        let supplementSchedules = UserDefaultsSupplementStackStore()
        // The same nutrient facts and reference group as the vitamins and minerals screen, so the list's
        // upper-limit notes say what that screen says.
        supplementStack = SupplementStackViewModel(
            store: journalStore, favorites: favoritesStore, schedules: supplementSchedules,
            lookup: SnapshotNutrientFacts(), referencePreferences: displayPreferences,
            preferences: displayPreferences,
            // Today's Apple Health totals, as the vitamins and minerals Day span adds them (#1292).
            healthToday: { [weak todayForLimits] in todayForLimits?.outsideIntake ?? .notConnected })
        goals = GoalsViewModel(store: goalStore, journal: journalStore, preferences: displayPreferences)
        medicationLog = MedicationLogViewModel(
            store: medicationStore, preferences: displayPreferences, eraser: medicationStore)
        let savedMealStore = UserDefaultsSavedMealStore()
        let savedMeals = SavedMealsModel(store: savedMealStore, journal: journalStore)
        self.savedMeals = savedMeals
        let reminderEraser = ReminderEraser(scheduler: reminderScheduler, erasures: reminderErasures)
        // Only the system scheduler also schedules the custom reminders; a test's fake leaves them out.
        var customReminderEraser: CustomReminderEraser?
        if let custom = Self.customReminderScheduling(of: reminderScheduler) {
            let store = UserDefaultsCustomReminderStore()
            reminderController.customReminders = CustomReminderController(
                store: store, permissions: custom, scheduler: custom, erasures: reminderErasures)
            customReminderEraser = CustomReminderEraser(store: store, scheduler: custom, erasures: reminderErasures)
        }
        // The medication reminders ride on the same system scheduler and the same erase stand-down.
        var medicationReminderEraser: MedicationReminderEraser?
        if let scheduling = Self.medicationReminderScheduling(of: reminderScheduler) {
            let store = UserDefaultsMedicationReminderStore()
            let controller = MedicationReminderController(
                store: store, permissions: scheduling, scheduler: scheduling, medications: medicationStore,
                preferences: displayPreferences, erasures: reminderErasures)
            reminderController.medicationReminders = controller
            medicationLog.reminders = controller
            medicationReminderEraser = MedicationReminderEraser(
                store: store, scheduler: scheduling, erasures: reminderErasures)
        }
        let medicationSweep = medicationReminderEraser
        // One link for the eraser and the connection model, so both see the same consent.
        let relayLink = RelayLink(connections: relayConnectionStore, consent: UserDefaultsRelayConsentStore())
        // The order the stores are erased in, and so the order their failures are listed in. The widget eraser runs
        // first so no publish announced before the erase can land after it. The reminder readback is not in this
        // list: it runs after the stores.
        let erasers = ConnectionsPrivacyViewModel.eraseOrder(
            Self.eraseStores(
                widgets: widgetSnapshotEraser, savedMeals: savedMealStore, supplements: supplementSchedules,
                dailyReminders: reminderEraser, customReminders: customReminderEraser,
                medicationReminders: medicationReminderEraser,
                relayConnection: RelayConnectionEraser(link: relayLink),
                journal: journalStore, favorites: favoritesStore, recipes: recipeStore, goals: goalStore,
                medications: medicationStore))
        // One gate for the Health delivery worker and Erase all data: the erase holds it while it runs, so no
        // delivery pass is between its busy check and its Health write while the stores are emptied (#841).
        let healthKitDeliveryGate = DeliveryRunGate()
        // The relay runner takes this gate, so an erase or a restore also stops a relay run.
        let relayDeliveryGate = DeliveryRunGate()
        let relayConnectionModel = RelayConnectionViewModel(
            link: relayLink, gate: relayDeliveryGate, pauseReason: { relayLink.pause?.negotiationReason })
        self.relayConnectionModel = relayConnectionModel
        connections = ConnectionsPrivacyViewModel(goals: goalStore,
            store: journalStore, favorites: favoritesStore, savedMeals: savedMealStore, medications: medicationStore,
            recipes: recipeStore, appVersion: Self.appVersion,
            erasers: erasers,
            preferences: displayPreferences,
            beforeErase: {
                if let owner = productSharing?.accountContext?.ownerID {
                    displayPreferences.setProductSharingPause(.erase, for: owner.uuidString)
                }
                account?.pauseSharingForErase()
                productSharing?.closeGate(reason: .erase)
            },
            afterSuccessfulErase: {
                displayPreferences.clearProductSharingPausesAfterErase()
                HealthKitReader.forgetReadAccess()
                // No Diary header keeps Apple Health figures read before the erase.
                journalModel.forgetHealthTotals()
                account?.refreshAfterErase()
                // The list is read again so no screen shows a meal the erase removed, and an Undo offer
                // for entries the erase already removed goes with it.
                savedMeals.load()
                savedMeals.clearUndo()
            },
            afterErase: { leftBehind in relayConnectionModel.afterErase(leftBehind: leftBehind) },
            eraseLocalAccount: {
                guard let account else { return }
                try await account.discardLocalSession()
            },
            remindersStillPending: {
                // The medication sweep finishes first, so the readback never runs ahead of the removal; a sweep
                // the system could not confirm is named as still there.
                let confirmed = await medicationSweep?.finishRemoval() ?? true
                var names = await ReminderReadback.namesStillPending(in: SystemPendingReminderCenter())
                if !confirmed, !names.contains("medication reminders") { names.append("medication reminders") }
                return names
            },
            deliveryGate: healthKitDeliveryGate, relayDeliveryGate: relayDeliveryGate)
        let privacy = connections
        relayConnectionModel.isBusy = { !privacy.canExport }
        let openFoodFacts = OpenFoodFactsProductLookup(
            client: OpenFoodFactsClient(appVersion: Self.appVersion))
        barcodeLookup = Self.makeBarcodeLookup(community: community, account: account)
        // USDA FoodData Central joins name search when the build carries a key; without one, search is
        // Open Food Facts alone, as before.
        let usdaKey = (Bundle.main.object(forInfoDictionaryKey: "USDA_FDC_API_KEY") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded build setting reads as the literal "$(USDA_FDC_API_KEY)"; that is no key.
        let usdaClient = usdaKey.flatMap { key -> USDAFoodDataClient? in
            key.isEmpty || key.contains("$(") ? nil : USDAFoodDataClient(apiKey: key)
        }
        householdPortions = usdaClient
        let usda = usdaClient.map { USDAProductNameSearch(client: $0) }
        productNameSearch = FoodDatabaseSearch(openFoodFacts: openFoodFacts, usda: usda)
        let totals = JournalSnapshotTotals(store: journalStore)
        // The flag the shortcuts and the widget read: true while Erase all data or a restore runs, so a
        // delivery pass writes nothing to Health and records nothing for entries that may be gone. Held strongly:
        // the view model lives as long as these services and holds nothing back, so there is no cycle.
        let busyConnections = connections
        let healthKitDelivery = HealthKitDeliveryWorker(
            store: journalStore,
            writer: HealthKitSampleWriter(),
            totals: { intakeID, revision in try await totals.totals(intakeID: intakeID, revision: revision) },
            isBusy: { await MainActor.run { !busyConnections.canExport } },
            gate: healthKitDeliveryGate
        )
        self.healthKitDelivery = healthKitDelivery
        let relayDelivery = RelayDeliveryRunner(
            store: journalStore, link: relayLink, gate: relayDeliveryGate,
            writerBundleID: Bundle.main.bundleIdentifier ?? "",
            transport: { RelayHTTPTransport(connection: $0) },
            isBusy: { await MainActor.run { !busyConnections.canExport } })
        self.relayDelivery = relayDelivery
        relayConnectionModel.didConnect = { _ = await relayDelivery.run(now: Date()) }
        relayConnectionModel.didDisconnect = {
            // One save per queued operation, so off the main actor.
            await Task.detached { relayDelivery.withdrawQueued() }.value
        }
        let healthKitDeliveryStatus = HealthKitDeliveryStatus(
            healthKitDelivery: healthKitDelivery, store: journalStore, accessDefaults: .standard)
        self.healthKitDeliveryStatus = healthKitDeliveryStatus
        // A delete is held for the Undo window; once it ends, run the same pass a write triggers, so the
        // delete reaches Health without waiting for the next foreground.
        let todayModel = today
        journalStore.addOnDeleteCommitted { [weak healthKitDeliveryStatus] _, sequence in
            Task { @MainActor in todayModel.deleteCommitted(sequence: sequence) }
            Task {
                try? await Task.sleep(for: .seconds(JournalUndo.deleteWindow + 0.5))
                await healthKitDeliveryStatus?.run(now: Date(), automatic: true)
                await relayDelivery.run(now: Date())
            }
        }
        appleHealth = AppleHealthConnectionViewModel(connector: healthKitDeliveryStatus)
        // A Health access change forgets the Diary's Health figures at once instead of at the next launch (#1107).
        appleHealth.onStateChange = { [journalModel] _ in journalModel.healthAccessChanged(now: Date()) }
        firstDayChecklist = FirstDayChecklistModel(
            store: journalStore, goals: goalStore, preferences: displayPreferences, health: appleHealth)
        // One reader for Today's activity card and the Diary's day headers, so both ask Health the same way.
        let healthReader = HealthKitReader()
        bodyActivity = BodyActivityViewModel(
            reader: healthReader, unitSystem: { [displayPreferences] in displayPreferences.unitSystem },
            weightPlan: { [goalStore] in try? goalStore.weightPlan() },
            medications: medicationStore, medicationPreferences: displayPreferences)
        // Each Diary day header adds what other apps logged to Apple Health that day, read as the day comes on screen.
        journal.healthDayReader = { start, end in await healthReader.outsideIntakeDay(from: start, to: end) }
        // Through the local `todayModel`: `self.today` cannot be read before every stored property is set.
        todayModel.healthDayReader = { start, end in await healthReader.outsideIntakeDay(from: start, to: end) }
        goals.latestHeightCentimeters = { [bodyActivity] in bodyActivity.readings.latestHeightCm }
        // Set after every stored property, so the Library can link to the supplement list.
        library.supplementStack = supplementStack
        library.medicationLog = medicationLog
        // The list follows the journal. Every reload of the app's screens, from any window, reloads the
        // Library, so an entry added, edited or deleted elsewhere shows on the list while it is open (a list
        // out of view reads everything when it appears). An erase or a restore replaces what the stores hold,
        // so the list drops what it read whether or not it is open. `@Published` sends before the value is
        // set, which is after the stores were written.
        let storesReplaced = connections.$eraseGeneration.dropFirst().map { _ in () }
            .merge(with: connections.$journalRestoreGeneration.dropFirst().map { _ in () })
        medicationLogRefresh = storesReplaced.sink { [weak medicationLog = self.medicationLog] _ in
            MainActor.assumeIsolated { medicationLog?.storesWereReplaced() }
        }
        supplementStackRefresh = [
            storesReplaced.sink { [weak stack = self.supplementStack] _ in
                MainActor.assumeIsolated { _ = stack?.storesWereReplaced(now: Date()) }
            },
            library.$sections.dropFirst().sink { [weak stack = self.supplementStack] _ in
                MainActor.assumeIsolated { _ = stack?.reloadIfShown(now: Date()) }
            },
        ]
        // Today counts the active energy toward the calorie goal when the person switched that on;
        // it reloads only when the figure changed, so a foreground does not load Today twice for nothing.
        // A new day starts with no Health readings on Today; read Health again so the day's own figures arrive.
        today.onDayChange = { [bodyActivity] in
            Task { await bodyActivity.load(now: Date()) }
        }
        bodyActivity.onRead = { [today, weak stack = self.supplementStack] readings in
            guard TodayViewModel.needsReload(
                activeEnergyKcal: today.activeEnergyKcal, outsideIntake: today.outsideIntake, for: readings
            ) else { return }
            today.activeEnergyKcal = readings.activeEnergyKcal
            today.outsideIntake = readings.outsideIntake
            today.load(now: Date())
            // The list's upper-limit check adds the same Health totals, so it reads again once they have arrived (#1292).
            stack?.reloadIfShown(now: Date())
        }
        if let productSharing {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak productSharing] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in await productSharing?.runDueOperations(now: Date()) }
            }
            connectivityMonitor = monitor
            monitor.start(queue: DispatchQueue(label: "product-sharing-connectivity"))
        }
        // Set once every stored property is, so the Journal and Search foods can reach saved meals.
        library.savedMeals = savedMeals
        journal.savedMeals = savedMeals
        // A restore writes the saved meals list as well as the journal, so the list is read again once its
        // generation advances, which is after every store has its new state.
        savedMealsRestoreRefresh = connections.$journalRestoreGeneration.dropFirst().sink { [weak savedMeals] _ in
            MainActor.assumeIsolated { savedMeals?.load() }
        }
    }

    /// The community client, or nil when the build carries no project settings. The client reads them from the
    /// bundle's Info.plist and keeps the session in the Keychain. One client serves the account, the barcode
    /// lookup and the label uploads. A build with a site key also gets the human check for the emailed code.
    private static func makeCommunity() -> CommunityClient? {
        try? CommunityClient.make(
            infoDictionary: Bundle.main.infoDictionary, store: KeychainCommunitySessionStore(),
            captcha: makeCaptcha())
    }

    /// Open Food Facts first. A barcode it does not find is asked of the community catalog, for a person who is
    /// signed in. Without an account the lookup is Open Food Facts alone, as before accounts existed.
    /// Barcodes resolve through the community catalog only (see CatalogOnlyBarcodeLookup).
    private static func makeBarcodeLookup(
        community: CommunityClient?, account: AccountViewModel?
    ) -> BarcodeProductLookup {
        let signedIn: (@MainActor @Sendable () -> Bool)? = account.map { account in
            { @MainActor @Sendable in account.phase == .signedIn }
        }
        return CatalogOnlyBarcodeLookup.make(community: community, isSignedIn: signedIn)
    }

    /// The human check for sign-in, or nil when the build has no site key. Without a provider the sign-in
    /// requests are sent as before, which is what a project without the check expects.
    private static func makeCaptcha() -> (any CommunityCaptcha)? {
        #if os(iOS)
        #if canImport(HCaptcha)
        return HCaptchaProvider.make(infoDictionary: Bundle.main.infoDictionary)
        #else
        return nil
        #endif
        #else
        return nil
        #endif
    }

    /// The marketing version from the bundle; the provider requires a User-Agent that names the app
    /// and its version. The debug "0" keeps the header well formed before the first build stamp.
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// The erase's stores, one labeled field per slot. Each argument goes to its own slot here, so a test can check
    /// that every store lands where it was given.
    static func eraseStores(
        widgets: WidgetSnapshotEraser, savedMeals: UserDefaultsSavedMealStore,
        supplements: UserDefaultsSupplementStackStore, dailyReminders: ReminderEraser,
        customReminders: CustomReminderEraser?, medicationReminders: MedicationReminderEraser? = nil,
        relayConnection: RelayConnectionEraser,
        journal: SwiftDataJournalStore, favorites: SwiftDataFavoritesStore,
        recipes: SwiftDataRecipeStore, goals: SwiftDataGoalStore, medications: SwiftDataMedicationStore
    ) -> ConnectionsPrivacyViewModel.EraseStores {
        let reminders: [JournalErasing] = [dailyReminders] + (customReminders.map { [$0] } ?? [])
            + (medicationReminders.map { [$0] } ?? [])
        return ConnectionsPrivacyViewModel.EraseStores(
            widgets: widgets, savedMeals: savedMeals, supplements: supplements, reminders: reminders,
            relayConnection: relayConnection, journal: journal, favorites: favorites, recipes: recipes, goals: goals, medications: medications)
    }

    /// The custom-reminder side of a scheduler, when it takes custom reminders. The system scheduler does; a fake may not.
    static func customReminderScheduling(
        of scheduler: ReminderScheduling
    ) -> (ReminderScheduling & CustomReminderScheduling)? {
        scheduler as? (ReminderScheduling & CustomReminderScheduling)
    }

    /// The medication-reminder side of a scheduler, when it takes them. The system scheduler does; a fake may not.
    static func medicationReminderScheduling(
        of scheduler: ReminderScheduling
    ) -> (ReminderScheduling & MedicationReminderScheduling)? {
        scheduler as? (ReminderScheduling & MedicationReminderScheduling)
    }

    /// Opens all five store files in `directory`, creating the directory and the files if needed.
    ///
    /// The directory is a parameter so a test can build a whole app on throwaway files instead of the
    /// real Application Support ones. The default is the app's own directory, unchanged.
    /// - Parameter displayPreferences: where the display settings live. A parameter so a test can pass
    ///   its own store rather than writing into the standard defaults domain.
    /// - Parameter reminderScheduler: the system's local notifications by default. A test passes a fake so
    ///   no notification is scheduled on the test device.
    /// - Parameter accountServiceOverride: a synthetic account service for checking the local-session erase
    ///   wiring. Nil in the app, where the account uses the community client.
    static func make(
        // No default, so no caller can erase a stand-in while the real item survives. The app passes the Keychain
        // store; tests run unsigned, where the Keychain refuses every call, and pass the in-memory one.
        relayConnectionStore: any RelayConnectionStore,
        directory: URL = defaultDirectory,
        displayPreferences: UserDefaultsDisplayPreferences = UserDefaultsDisplayPreferences(),
        reminderScheduler: ReminderScheduling,
        productService: (any CommunityProductServicing)? = nil,
        accountServiceOverride: CommunityAccountServicing? = nil,
        widgetSnapshotEraser: WidgetSnapshotEraser = WidgetSnapshotEraser()
    ) throws -> AppServices {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Which destinations the journal queues work for.
        //
        // **`.healthKit` only, in every build.** Queuing is not writing: an operation waits in the
        // outbox until the person connects Apple Health in Settings, and `HealthKitDeliveryStatus`
        // starts no automatic run before Health has been asked about every mapped type. An entry
        // logged before connecting is therefore written when they connect, and nothing reaches Health
        // for someone who never does (docs/healthkit-writer.md).
        //
        // The relay is queued only for entries logged after the person connected a receiver, and not at all
        // without one.
        let relayConsent = UserDefaultsRelayConsentStore()
        let journalStore: SwiftDataJournalStore
        do {
            journalStore = try SwiftDataJournalStore(
                url: directory.appendingPathComponent("journal.store"),
                enabledDestinations: [.healthKit, .relay],
                relayAccepts: { relayConsent.covers(entryLoggedAt: $0) }
            )
        } catch {
            throw StoreStartupError.journal(error)
        }
        // Best effort: the retention pass runs only here, at launch, and a failure never blocks launch.
        _ = try? journalStore.pruneAcknowledgedOutbox(now: Date())
        let favoritesStore: SwiftDataFavoritesStore
        do {
            favoritesStore = try SwiftDataFavoritesStore(url: directory.appendingPathComponent("favorites.store"))
        } catch {
            journalStore.close()
            throw StoreStartupError.favorites(error)
        }
        let recipeStore: SwiftDataRecipeStore
        do {
            recipeStore = try SwiftDataRecipeStore(url: directory.appendingPathComponent("recipes.store"))
        } catch {
            favoritesStore.close()
            journalStore.close()
            throw StoreStartupError.recipes(error)
        }
        let goalStore: SwiftDataGoalStore
        do {
            goalStore = try SwiftDataGoalStore(url: directory.appendingPathComponent("goals.store"))
        } catch {
            recipeStore.close()
            favoritesStore.close()
            journalStore.close()
            throw StoreStartupError.goals(error)
        }
        // Never blocks launch: a file that cannot be opened is retried on each read, and the Medication log offers
        // to clear it.
        let medicationURL = directory.appendingPathComponent("medications.store")
        let medicationStore = SwiftDataMedicationStore(retryingOpenAt: medicationURL)
        return AppServices(
            journalStore: journalStore, favoritesStore: favoritesStore, recipeStore: recipeStore,
            goalStore: goalStore, medicationStore: medicationStore, displayPreferences: displayPreferences,
            reminderScheduler: reminderScheduler, productService: productService,
            accountServiceOverride: accountServiceOverride, widgetSnapshotEraser: widgetSnapshotEraser,
            relayConnectionStore: relayConnectionStore)
    }

    /// Which store file failed to open at startup, so the failure screen names the right one.
    enum StoreStartupError: LocalizedError {
        case journal(Error)
        case favorites(Error)
        case recipes(Error)
        case goals(Error)

        var errorDescription: String? {
            switch self {
            case .journal(let error):
                return "The journal store file could not be opened: \(error.localizedDescription)"
            case .favorites(let error):
                return "The favorites store file could not be opened: \(error.localizedDescription)"
            case .recipes(let error):
                return "The recipes store file could not be opened: \(error.localizedDescription)"
            case .goals(let error):
                return "The daily goals store file could not be opened: \(error.localizedDescription)"
            }
        }
    }

    /// Application Support/HealthNutrition, created on first use.
    ///
    /// Nonisolated because it is the default argument of `make(directory:)` below, and a default
    /// argument is evaluated in a nonisolated context. It touches nothing but `FileManager`, so it has
    /// no reason to be on the main actor anyway.
    nonisolated static var defaultDirectory: URL {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HealthNutrition", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
