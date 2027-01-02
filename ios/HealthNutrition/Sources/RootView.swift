import Combine
import Foundation
import SwiftUI
import UIKit
import NutritionJournal
import NutritionDomain
import NutritionUI

/// Messages the add flow shows, named here so a test can pin the wording.
enum AddFlowMessage {
    static let productDetailsFailed = "Could not open product details."
}

/// The tab shell: Today, Diary (the journal), Library and Trends, all reading the same store.
@MainActor
struct RootView: View {
    let services: AppServices
    /// Observed rather than reached through `services`, so publishing a change on it re-evaluates this
    /// shell. Reading it through the plain property left the erase handler below waiting for some
    /// unrelated change before it ran, with erased entries still on screen.
    @ObservedObject var connections: ConnectionsPrivacyViewModel

    @State private var showingWelcome: Bool
    /// The welcome is skipped while the design-system screenshots are captured, so the shell's own
    /// picture is not covered by it.
    private static var skipsWelcome: Bool {
        #if DEBUG
        return isCapturingScreenshots
        #else
        return false
        #endif
    }
    /// One presentation is never switched off and another on in the same action: the second is asked
    /// for here and shown when the first has finished going away.
    @State private var settingsAfterWelcome = false
    @State private var settingsAfterAdding = false
    /// Sign-in opened over Search foods, so the query and results stay on screen after signing in.
    @State private var presentSignInOverSearch = false
    @State private var welcomeAfterSettings = false
    /// Confirms a save whose screen has closed, on the tab bar or on the screen the person lands on.
    @State private var saveNotice: SaveNotice?
    /// Confirms a recipe save; the recipe list stays open in its own sheet, so it confirms there.
    @State private var recipeNotice: SaveNotice?
    /// Confirms a save made inside the Add cover, which stays up while details are pushed.
    @State private var addNotice: SaveNotice?

    @State private var selection: AppTab = .today
    @State private var addHome: AddHomeViewModel?
    @State private var libraryEditor: LibraryProductEditor?
    @State private var pendingLibraryDetails: CustomProductRevision?
    @State private var productSearchModel: CommunityProductSearchViewModel?
    @State private var addIntakeModel: AddIntakeViewModel?
    @State private var confirmDiscardAdd = false
    /// Live copy of the open Add form's `hasTypedInput`, so the sheet can refuse a swipe down while it holds input.
    @State private var addFormHasTypedInput = false
    @State private var labelCapture: LabelCaptureViewModel?
    @StateObject private var addNavigation = AddNavigationModel()
    @State private var addFlowError: String?
    @State private var selectedIntakeID: String?
    /// The Diary row the open entry zooms from. Set only when an entry is opened from the Diary and cleared when one is
    /// opened from anywhere else, so those open plainly. It is not cleared on dismiss, so the zoom back keeps its source.
    @State private var zoomSourceID: String?
    /// Links a Diary row to the entry sheet, so the sheet opens as a zoom from the row that was tapped.
    @Namespace private var entryZoom

    private func selectEntry(_ id: String, fromDiary: Bool = false) {
        zoomSourceID = fromDiary ? id : nil
        selectedIntakeID = id
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the settings sheet is up, and whether it opens straight onto the daily goals (Today's
    /// "Edit goals" link) rather than onto the settings list.
    @State private var showingSettings = false
    @State private var settingsOpensGoals = false
    /// Held rather than kept as plain view state, so the erase below closes the recipe sheet and drops
    /// its routes through one method a test can call.
    @StateObject private var recipeNavigation = RecipeNavigation()
    @State private var recipeList: RecipeListViewModel
    @Environment(\.scenePhase) private var scenePhase
    /// Today's view model, observed so this body is re-evaluated when its values change. Read only for
    /// the water total below, which is the one journal write that does not go through `reload()`.
    @ObservedObject var todayModel: TodayViewModel
    /// The app's one HealthKit delivery driver: the automatic runs below, the Apple Health row in
    /// Settings and the debug section all act on this same state.
    private var healthKitDeliveryStatus: HealthKitDeliveryStatus { services.healthKitDeliveryStatus }
    #if DEBUG
    /// The design-system screenshots run a debug build with `SCREENSHOT_DIR` set. They leave out the
    /// debug-only HealthKit tab and delivery line so the pictures show the app's own screens.
    private static let isCapturingScreenshots = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] != nil
    /// The debug tab is opt-in (`SHOW_HEALTHKIT_TAB` set): with it, the tab bar holds six items and the system
    /// moves the Add tab behind a More button, which the UI tests and the screenshots must not see.
    private static let showsHealthKitTab = !isCapturingScreenshots
        && ProcessInfo.processInfo.environment["SHOW_HEALTHKIT_TAB"] != nil
    // One runner for the app's lifetime, so the transcript survives tab switches. It is handed the
    // same delivery status the debug section shows, so a request made here reaches the real writer.
    @State private var healthKitSpike: HealthKitSpikeRunner
    #endif

    init(services: AppServices) {
        self.services = services
        _connections = ObservedObject(wrappedValue: services.connections)
        _showingWelcome = State(initialValue: !services.displayPreferences.hasSeenWelcome && !Self.skipsWelcome)
        _recipeList = State(initialValue: RecipeListViewModel(store: services.recipeStore))
        _todayModel = ObservedObject(wrappedValue: services.today)
        #if DEBUG
        _healthKitSpike = State(initialValue: HealthKitSpikeRunner(deliveryStatus: services.healthKitDeliveryStatus))
        #endif
    }

    private enum AppTab: Hashable {
        case today
        case journal
        case library
        case trends
        /// The separated Add tab. It is never the shown tab: choosing it opens Add.
        case add
        #if DEBUG
        case spike
        #endif
    }

    /// Routes a tab choice: Add opens the Add flow and leaves the shown tab selected.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { selection },
            set: { requested in
                let outcome = AddTabSelection.resolve(requested: requested, current: selection, add: AppTab.add)
                selection = outcome.selection
                if outcome.opensAdd { startAddingIntake() }
            })
    }

    var body: some View {
        TabView(selection: tabSelection) {
            Tab("Today", systemImage: "sun.max", value: AppTab.today) {
                NavigationStack {
                    TodayView(
                        model: services.today,
                        onAddIntake: { startAddingIntake() },
                        onEditGoals: { openSettings(goals: true) },
                        // Today's rows are the same entries the Journal lists, so they open the same
                        // entry screen: an entry logged late on the wrong day is corrected from where
                        // it is noticed rather than only from the Journal tab.
                        onSelect: { selectEntry($0) },
                        onAddToMeal: { meal in self.startAddingIntake(meal: meal) },
                        checklist: services.firstDayChecklist,
                        onOpenUnits: { self.openSettings(goals: false) },
                        bodyActivity: services.bodyActivity,
                        supplementStack: services.supplementStack,
                        onSupplementLogged: { reload() },
                        medicationLog: services.medicationLog
                    )
                    .toolbar { settingsToolbar }
                    #if DEBUG
                    // One line, because a delivery that is parked or waiting for a person should be visible
                    // where the entries it belongs to are, not only on the debug tab. Debug builds only.
                    .safeAreaInset(edge: .bottom) {
                        if !Self.isCapturingScreenshots {
                            Text(healthKitDeliveryStatus.summaryLine)
                                .font(.footnote)
                                // Automatic runs no longer read the queue, so read it when the line appears.
                                .onAppear { healthKitDeliveryStatus.refresh() }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal)
                        }
                    }
                    #endif
                }
                // The save line sits inside each tab, so it rests above the tab bar and never covers it.
                .saveConfirmationLine(saveNotice)
            }

            Tab("Diary", systemImage: "book.closed", value: AppTab.journal) {
                NavigationStack {
                    JournalView(
                        model: services.journal, onSelect: { selectEntry($0, fromDiary: true) },
                        onAddToMeal: { meal in self.startAddingIntake(meal: meal) },
                        entryZoom: entryZoom)
                        .toolbar { settingsToolbar }
                }
                .saveConfirmationLine(saveNotice)
            }

            // In a navigation stack like the other two tabs. Settings, goals and the privacy screen are
            // reached from the gear on every tab, not from here.
            Tab("Library", systemImage: "square.grid.2x2", value: AppTab.library) {
                NavigationStack {
                    LibraryView(
                        model: services.library, onAdded: { reload() }, onOpenRecipes: { openRecipes() },
                        onOpen: { template in self.openAddDetails(prefilledFrom: template) },
                        onProduct: { product in self.startProductDetails(product) },
                        onEditProduct: { product in self.presentLibraryEditor(revision: product) },
                        onLegacyProduct: { draft in self.presentLibraryEditor(legacy: draft) },
                        onSearchProducts: { self.startProductSearch() },
                        onNewProduct: { self.presentLibraryEditor() }
                    )
                    .navigationTitle("Library")
                    .toolbar { settingsToolbar }
                    // Editing from the Library opens the editor on its own, not inside the Add flow, so Cancel and Save return here.
                    .sheet(item: $libraryEditor, onDismiss: {
                        // Details open only once the editor sheet has gone, so the two presentations do not collide.
                        if let product = self.pendingLibraryDetails {
                            self.pendingLibraryDetails = nil
                            self.startProductDetails(product)
                        }
                    }) { editor in
                        LibraryProductEditorSheet(model: editor.model, sharing: services.library.productSharing) { product, openDetails in
                            services.library.load()
                            if openDetails { self.pendingLibraryDetails = product }
                            self.saveNotice = SaveNotice(SaveLabels.productSaved(afterSharePromiseLost: editor.model.savedLocallyAfterSharePromise))
                            self.libraryEditor = nil
                        }
                    }
                }
                .saveConfirmationLine(saveNotice)
                .sheet(isPresented: $recipeNavigation.showingRecipes) {
                    recipesSheet
                }
            }

            Tab("Trends", systemImage: "chart.bar", value: AppTab.trends) {
                NavigationStack {
                    TrendsView(today: services.today, journal: services.journal)
                        .toolbar { settingsToolbar }
                }
                .saveConfirmationLine(saveNotice)
            }

            #if DEBUG
            // Debug builds only: the real HealthKit delivery driver, then the spike that measured how
            // HealthKit resolves a repeated sync identifier. Not in the screenshots.
            if Self.showsHealthKitTab {
                Tab("HealthKit", systemImage: "waveform.path.ecg", value: AppTab.spike) {
                    NavigationStack {
                        List {
                            HealthKitDeliveryDebugSection(status: healthKitDeliveryStatus)
                            HealthKitSpikeSteps(runner: healthKitSpike)
                        }
                        .navigationTitle("HealthKit")
                    }
                }
            }
            #endif

            // Drawn apart from the other tabs by the system. Choosing it opens Add (see tabSelection).
            Tab(AddIntakeAction.title, systemImage: "plus", value: AppTab.add, role: .search) {
                    Color.clear
            }
        }
        .saveFeedback(saveNotice)
        // One entry sheet for the whole shell, so Today and the Journal open the same screen: both
        // name an entry into `selectedIntakeID` and one sheet presents over whichever tab is showing.
        // Hanging it on a single tab would leave the other tab's rows dead.
        // Every way out of the entry reloads the screens behind it: Done and Close, and also a swipe down after
        // Log again or a partial Log on other days, which write entries without going through `onFinished`.
        .sheet(isPresented: detailSheetPresented, onDismiss: { self.reload() }) {
            entrySheetContent {
                if let intakeID = selectedIntakeID {
                    EntryDetailView(
                        model: EntryDetailViewModel(
                            store: services.journalStore, intakeID: intakeID,
                            preferences: services.displayPreferences),
                        now: { Date() },
                        // Closing the sheet runs its `onDismiss`, which reloads.
                        onFinished: { selectedIntakeID = nil },
                        onSaved: { self.saveNotice = SaveNotice(SaveLabels.entrySaved) },
                        // A re-armed delivery is sent by the next pass, so one is run now; the open entry
                        // reloads its own model when it settles, so it shows what the pass decided.
                        onRetried: {
                            await healthKitDeliveryStatus.runAndSettle()
                        },
                        // The receiver may not answer for a while, so the entry is reloaded before this too.
                        onRetriedSlow: {
                            await services.relayDelivery.run(now: Date())
                            services.relayConnectionModel.refresh()
                        }
                    )
                }
            }
        }
        // Settings from the gear on any tab, in its own navigation stack so the goals and the privacy
        // screen push inside it.
        .sheet(isPresented: $showingSettings, onDismiss: {
            // The form clears these when it disappears, but not when the sheet closes from a pushed screen.
            self.connections.clearExport()
            self.connections.clearImport()
            self.reload()
            if self.welcomeAfterSettings {
                self.welcomeAfterSettings = false
                self.showingWelcome = true
            }
        }) {
            NavigationStack {
                AppSettingsView(
                    goals: services.goals, connections: connections, reminders: services.reminders,
                    account: services.account, appleHealth: services.appleHealth,
                    relay: services.relayConnectionModel,
                    appBundleID: Bundle.main.bundleIdentifier ?? "",
                    medicationLog: services.medicationLog,
                    now: { Date() }, opensGoals: settingsOpensGoals,
                    onShowWelcome: { self.welcomeAfterSettings = true; self.showingSettings = false },
                    onShowGettingStarted: { self.showingSettings = false },
                    gettingStarted: self.services.firstDayChecklist
                )
            }
        }
        // The welcome, shown once: on the first launch, and again when Settings asks for it. Settings
        // is opened from this cover's dismissal when Restore was chosen, never in the same action.
        .fullScreenCover(isPresented: $showingWelcome, onDismiss: {
            if self.settingsAfterWelcome {
                self.settingsAfterWelcome = false
                self.openSettings(goals: false)
            }
        }) {
            WelcomeView(
                onStart: {
                    self.services.displayPreferences.setHasSeenWelcome(true)
                    self.showingWelcome = false
                },
                onRestore: {
                    self.services.displayPreferences.setHasSeenWelcome(true)
                    self.settingsAfterWelcome = true
                    self.showingWelcome = false
                })
        }
        // The checklist's steps are read when the shell appears; later reads come from reload().
        .onAppear { self.services.firstDayChecklist.load() }
        // The daily reminder's pending request is brought in line with its setting at launch. It never
        // asks for permission here; that happens only when a person switches the reminder on.
        .task { await self.services.reminders.syncOnLaunch() }
        // Restore a stored sign-in at launch, not when Settings first opens, so the catalog lookup and the
        // upload gate work from the first screen.
        .task {
            await self.services.account?.load()
            await self.services.productSharing?.runDueOperations(now: Date())
        }
        // A shortcut wrote an entry in this process: reload and deliver as after an add made in the app.
        .onReceive(NotificationCenter.default.publisher(for: AppServicesRegistry.journalWrittenByShortcut)) { _ in
            reload()
        }
        // Today's totals depend on the local day: recompute them when the app comes back to the
        // foreground, e.g. after midnight or a time-zone change while it stayed on one tab.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload()
                Task { await self.services.reminders.syncOnLaunch() }
                Task {
                    await self.services.account?.refreshProductSharing()
                    await self.services.productSharing?.runDueOperations(now: Date())
                }
            }
        }
        // An erase in Settings empties the stores these tabs read, so their
        // held values go with it rather than showing entries that no longer exist.
        .onChange(of: connections.eraseGeneration) { _, _ in
            // A recipe detail or editor holds its own copy of the recipe, so close those routes too:
            // otherwise an erased recipe stays on screen and can still be logged.
            recipeNavigation.reset()
            self.finishAdding()
            reload()
            recipeList.load()
            services.goals.reloadAfterErase()
            services.firstDayChecklist.load()
        }
        // A restore writes the journal without going through the normal view-model reload path. This
        // generation advances for a successful or partial restore so held Today/Journal rows catch up.
        .onChange(of: connections.journalRestoreGeneration) { _, _ in
            reload()
        }
        // A restore on the Connections and privacy screen writes the journal without going through
        // `reload()`, so it is watched here. The restore queues nothing of its own; this is here so a
        // restore that follows a parked delivery is delivered like any other journal change.
        .onChange(of: connections.importState) { _, _ in
            deliverToHealthKit()
        }
        // The water button on Today writes through its own view model and does not reload the tabs, so
        // it is the one journal change `reload()` never sees. Watching the total covers it and its undo.
        // Observed rather than read through `services`, so the change is actually delivered to this body.
        .onChange(of: todayModel.waterTotalMilliliters) { _, _ in
            deliverToHealthKit()
        }
        .sheet(item: $addHome, onDismiss: {
            // A swipe down ends Add here without finishAdding(); the same cleanup runs before Settings opens.
            self.finishAdding()
            if self.settingsAfterAdding { self.settingsAfterAdding = false; self.openSettings(goals: false) }
        }) { home in
            NavigationStack(path: self.$addNavigation.path) {
                AddHomeView(
                    model: home,
                    onBarcode: { self.openAddRoute(.barcodeScanner, home: home) },
                    onLabel: { self.openAddRoute(.labelScanner, home: home) },
                    onLibrary: { self.openAddRoute(.library, home: home) },
                    onType: { self.openAddRoute(.details(nil), home: home) },
                    onChanged: { self.reload() },
                    onNewProduct: { self.openProductEditor(home: home) },
                    onSearchProducts: { self.openAddRoute(.productSearch, home: home) },
                    onOpen: { template in self.openTemplate(template, home: home) },
                    onSavedMeals: AddSavedMealsViewModel.showsTile(savedMealCount: services.savedMeals.meals.count)
                        ? { self.openAddRoute(.savedMeals, home: home) } : nil
                )
                // A failed Details action from a Recent row shows here, as it does on the picker.
                .overlay(alignment: .bottom) {
                    if let message = self.addFlowError { InlineNotice(message, tone: .failed) }
                }
                .navigationDestination(for: AddRoute.self) { route in
                    self.addDestination(route, home: home)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            // Live state: a form still on the stack with typed input asks; a form already popped
                            // (its model is kept until the flow ends) does not.
                            if !self.addNavigation.path.isEmpty && self.addIntakeModel?.hasTypedInput == true {
                                self.confirmDiscardAdd = true
                            } else {
                                self.finishAdding()
                            }
                        }
                    }
                }
                .confirmationDialog("Discard this entry?", isPresented: $confirmDiscardAdd, titleVisibility: .visible) {
                    Button("Discard", role: .destructive) { self.finishAdding() }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            // A swipe down closes an empty Add like Cancel; a form still on the stack with typed input refuses it.
            .interactiveDismissDisabled(!self.addNavigation.path.isEmpty && self.addFormHasTypedInput)
            .saveConfirmation(addNotice)
            .onReceive(self.addIntakeModel?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in
                DispatchQueue.main.async { self.addFormHasTypedInput = self.addIntakeModel?.hasTypedInput == true }
            }
            .onChange(of: self.addNavigation.path.count) { _, _ in
                self.addFormHasTypedInput = self.addIntakeModel?.hasTypedInput == true
            }
        }
    }

    /// The gear on every tab. Opens Settings.
    @ToolbarContentBuilder
    private var settingsToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                openSettings(goals: false)
            } label: {
                Image(systemName: "gearshape")
                    .accessibilityLabel("Settings")
            }
            .accessibilityLabel("Settings")
        }
    }

    /// Opens Settings, onto the daily goals where Today's "Edit goals" asked for them.
    private func openSettings(goals: Bool) {
        settingsOpensGoals = goals
        showingSettings = true
    }

    private func startAddingIntake(meal: MealLabel? = nil) {
        self.addNavigation.reset()
        self.addFlowError = nil
        // Read before Add shows, so the Saved meal tile knows whether any meal exists.
        self.services.savedMeals.load()
        self.addHome = self.makeAddHome(meal: meal)
    }

    private func makeAddHome(meal: MealLabel?) -> AddHomeViewModel {
        let services = self.services
        return AddHomeViewModel(
            store: services.journalStore, meal: meal,
            scannerAvailability: AddScannerAvailability.forSupport(BarcodeScanner.isSupported),
            lookup: services.barcodeLookup, preferences: services.displayPreferences,
            labelSubmitter: services.community,
            portionLookup: services.householdPortions,
            isSharingAllowed: { services.account?.sharingAllowed ?? false })
    }

    /// Opens Add on its details form, prefilled from a Library item. Nothing is logged until Save.
    private func openAddDetails(prefilledFrom template: RepeatTemplate) {
        // Nothing to prefill: report it and open nothing.
        guard !template.components.isEmpty else {
            self.services.library.reportOpenFailure()
            return
        }
        // The form is built before anything is presented, so a failure presents nothing.
        let home = self.makeAddHome(meal: LibraryViewModel.mealLabel(for: template))
        let model: AddIntakeViewModel
        do {
            model = try home.makeDetails(prefill: template, now: Date())
        } catch {
            self.services.library.reportOpenFailure()
            return
        }
        self.addNavigation.reset()
        self.addFlowError = nil
        self.addHome = home
        self.addIntakeModel = model
        self.addNavigation.path.append(.details(AddPrefill(model: model)))
    }

    private func openProductDetails(_ product: CustomProductRevision, home: AddHomeViewModel) {
        do { try addNavigation.openProduct(product, home: home, now: Date()); services.library.load() }
        catch { addFlowError = AddFlowMessage.productDetailsFailed }
    }
    private func startProductDetails(_ product: CustomProductRevision) {
        startAddingIntake()
        if let home = addHome { openProductDetails(product, home: home) }
    }
    private func openProductEditor(home: AddHomeViewModel, revision: CustomProductRevision? = nil, legacy: LegacyCustomProductDraft? = nil) {
        let editor = CustomProductEditorViewModel(store: services.journalStore, revision: revision, legacy: legacy, sharing: services.productSharing)
        addNavigation.path.append(.productEditor(ProductEditorPrefill(model: editor)))
    }
    private func presentLibraryEditor(revision: CustomProductRevision? = nil, legacy: LegacyCustomProductDraft? = nil) {
        let model = CustomProductEditorViewModel(store: services.journalStore, revision: revision, legacy: legacy, sharing: services.productSharing)
        libraryEditor = LibraryProductEditor(model: model)
    }
    private func startProductSearch() {
        startAddingIntake()
        if let home = addHome { openAddRoute(.productSearch, home: home) }
    }

    /// Shows a confirmation on the Add cover. It expires after a few seconds, so closing the cover later does not replay it.
    private func confirmInAddCover(_ message: String) {
        let notice = SaveNotice(message)
        addNotice = notice
        Task {
            try? await Task.sleep(for: .seconds(3))
            if addNotice == notice { addNotice = nil }
        }
    }

    private func finishAdding() {
        // The sheet's own confirmation ends with the sheet: it was already shown and announced there.
        self.addNotice = nil
        self.addNavigation.reset()
        self.addHome = nil
        self.addIntakeModel = nil
        self.labelCapture = nil
        self.productSearchModel = nil
        self.reload()
    }

    private func openAddRoute(_ route: AddRoute, home: AddHomeViewModel) {
        switch route {
        case .barcodeScanner:
            self.addIntakeModel = home.makeDetails(now: Date())
        case .labelScanner:
            self.labelCapture = LabelCaptureViewModel()
            self.addIntakeModel = home.makeDetails(now: Date())
        case .details:
            self.addIntakeModel = home.makeDetails(now: Date())
        case .productSearch:
            self.productSearchModel = CommunityProductSearchViewModel(store: services.journalStore, service: services.productService,
                openFoodFacts: services.productNameSearch, isSignedIn: { services.account?.phase == .signedIn })
        case .productEditor, .library, .savedMeals: break
        }
        self.addNavigation.path.append(route)
    }

    private func pushLabelScanner(keeping model: AddIntakeViewModel) {
        self.addIntakeModel = model
        self.labelCapture = LabelCaptureViewModel()
        self.addNavigation.path.append(.labelScanner)
    }

    /// Opens the details form prefilled from a favorite or recent picked in Add. Nothing is logged until Save.
    private func openTemplate(_ template: RepeatTemplate, home: AddHomeViewModel) {
        // The picker and Search foods share this message: one screen's failure must not show on the other.
        self.addFlowError = nil
        do {
            let model = try home.makeDetails(prefill: template, now: Date())
            // A meal chosen on Add wins. With none chosen (Search foods opened from the Library tab starts
            // with none), the item keeps the meal it was logged under, as a tap in the Library does.
            if home.meal == nil { model.meal = LibraryViewModel.mealLabel(for: template) }
            self.addIntakeModel = model
            self.addNavigation.path.append(.details(AddPrefill(model: model)))
        } catch {
            self.addFlowError = "Could not open this item. Its saved product may no longer be available."
        }
    }

    @ViewBuilder
    private func addDestination(_ route: AddRoute, home: AddHomeViewModel) -> some View {
        switch route {
        case .barcodeScanner:
            if let model = self.addIntakeModel {
                AddBarcodeDestination(model: model,
                    onScanned: { barcode in
                        await home.scannedBarcode(barcode, into: model)
                    },
                    onFound: { self.addNavigation.path.append(.details(AddPrefill(model: model))) },
                    onLabel: { self.pushLabelScanner(keeping: model) },
                    onType: { self.addNavigation.path.append(.details(AddPrefill(model: model))) })
            }
        case .labelScanner:
            if let capture = self.labelCapture, let model = self.addIntakeModel {
                LabelCaptureSheet(model: capture) { product in
                    model.applyLabelProduct(product, fromLabelCapture: true)
                    self.addNavigation.path.append(.details(AddPrefill(model: model)))
                }
            }
        case .library:
            AddLibraryPicker(library: self.services.library, recipes: self.recipeList,
                onPick: { self.openTemplate($0, home: home) }, onRecipe: { item in
                    do {
                        guard let version = try self.services.recipeStore.version(
                            recipeID: item.id, number: item.versionNumber) else {
                            self.addFlowError = "This recipe is no longer available."
                            return
                        }
                        let model = try home.makeDetails(recipe: version, now: Date())
                        self.addIntakeModel = model
                        self.addNavigation.path.append(.details(AddPrefill(model: model)))
                    } catch RecipeError.nothingToLog {
                        self.addFlowError = "No nutrient value is known, so nothing was logged."
                    } catch {
                        self.addFlowError = "Could not read this recipe."
                    }
                }, onProduct: { self.openProductDetails($0, home: home) },
                onSearchProducts: { self.openAddRoute(.productSearch, home: home) })
                .overlay(alignment: .bottom) {
                    if let message = self.addFlowError { InlineNotice(message, tone: .failed) }
                }
                // A picker error is the picker's own: it is cleared when the picker goes away, so it
                // never shows on Add home. Library product errors are set elsewhere and are not touched.
                .onDisappear { self.addFlowError = nil }
        case .savedMeals:
            AddSavedMealsView(
                savedMeals: self.services.savedMeals, meal: home.meal,
                calories: { SavedMealCards.kilocalories(of: $0, store: self.services.journalStore) },
                onLogged: { self.reload() })
        case .productEditor(let editor):
            CustomProductEditorView(model: editor.model, sharing: services.library.productSharing) { product, openDetails in
                services.library.load()
                self.confirmInAddCover(SaveLabels.productSaved(afterSharePromiseLost: editor.model.savedLocallyAfterSharePromise))
                // Save leaves the editor: it is the top of the Add path, so Save never stays on it.
                if case .productEditor(let current) = self.addNavigation.path.last, current.model === editor.model {
                    self.addNavigation.path.removeLast()
                }
                if openDetails { self.openProductDetails(product, home: home) }
            }
        case .productSearch:
            if let search = productSearchModel {
                CommunityProductSearchView(model: search,
                    onSelect: { self.openProductDetails($0, home: home) },
                    onLegacy: { self.openProductEditor(home: home, legacy: $0) },
                    onSignIn: SearchSignIn.choose(hasAccount: self.services.account != nil) == .presentOverSearch
                        ? { self.presentSignInOverSearch = true } : nil,
                    onOpenFoodFacts: { self.addNavigation.openLookedUp($0, kind: $1, home: home) },
                    library: self.services.library, onPick: { self.openTemplate($0, home: home) },
                    focusSearchOnAppear: true,
                    onSaved: { self.confirmInAddCover(SaveLabels.productSaved) })
                .sheet(isPresented: $presentSignInOverSearch) {
                    if let account = self.services.account { SignInSheet(model: account) }
                }
                    .overlay(alignment: .bottom) {
                        if let message = self.addFlowError { InlineNotice(message, tone: .failed) }
                    }
                    // An item the picker could not open must not read as a failure on this screen.
                    .onAppear { self.addFlowError = nil }
            }
        case .details(let prefill):
            if let model = prefill?.model ?? self.addIntakeModel {
                AddIntakeView(model: model, now: { Date() },
                    onSaved: {
                        self.finishAdding()
                        // After finishing, so an earlier product confirmation does not replace this one.
                        self.saveNotice = SaveNotice(SaveLabels.loggedToDiary)
                    },
                    onScanLabel: home.scannerAvailability.label ? {
                        self.pushLabelScanner(keeping: model)
                    } : nil)
            }
        }
    }

    /// The recipes screen, in its own navigation stack so the recipe screens push over each other
    /// without adding a tab. Personal only: nothing here is shared or synced.
    private var recipesSheet: some View {
        NavigationStack(path: $recipeNavigation.path) {
            RecipeListView(
                model: recipeList,
                onNew: { recipeNavigation.path.append(.editor(nil)) },
                onOpen: { item in
                    if let version = try? services.recipeStore.version(
                        recipeID: item.id, number: item.versionNumber) {
                        recipeNavigation.path.append(.detail(version))
                    }
                }
            )
            .saveConfirmation(recipeNotice)
            .toolbar {
                // The list is the root of its own stack, so it has no Back; Close is the way out of the sheet.
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { recipeNavigation.showingRecipes = false }
                }
            }
            .navigationDestination(for: RecipeRoute.self) { route in
                switch route {
                case .detail(let version):
                    RecipeDetailView(
                        model: RecipeDetailViewModel(version: version, journal: services.journalStore),
                        now: { Date() },
                        onEdit: { recipeNavigation.path.append(.editor(version)) },
                        onLogged: { reload() }
                    )
                case .editor(let version):
                    RecipeEditorView(
                        model: RecipeEditorViewModel(store: services.recipeStore, editing: version),
                        now: { Date() },
                        onSaved: {
                            // Back to the list: a detail screen would still hold the version it
                            // was opened with, and saving writes a new one.
                            recipeNavigation.path = []
                            recipeList.load()
                            recipeNotice = SaveNotice(SaveLabels.recipeSaved)
                        }
                    )
                }
            }
        }
    }

    /// Opens the recipes screen from a clean stack.
    private func openRecipes() {
        recipeNavigation.open()
    }

    /// The entry sheet's navigation stack. It zooms from the Diary row that was tapped (a row with no source opens as a
    /// sheet normally), and keeps the standard presentation when Reduce Motion is on.
    @ViewBuilder
    private func entrySheetContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let stack = NavigationStack { content() }
        if !reduceMotion, let source = zoomSourceID {
            stack.navigationTransition(.zoom(sourceID: source, in: entryZoom))
        } else {
            stack
        }
    }

    /// The journal row being edited, or nil when nothing is open.
    private var detailSheetPresented: Binding<Bool> {
        Binding(
            get: { selectedIntakeID != nil },
            set: { isPresented in
                if !isPresented { selectedIntakeID = nil }
            })
    }

    private func reload(now: Date = Date()) {
        services.today.load(now: now)
        services.journal.load(now: now)
        // The Diary's today header adds Apple Health, so a reload reads today's Health again.
        Task { await services.journal.refreshTodayHealthTotals(now: now) }
        services.library.load()
        services.firstDayChecklist.load()
        Task { await services.bodyActivity.load(now: now) }
        deliverToHealthKit(now: now)
    }

    /// Runs one HealthKit delivery pass. It does nothing until the person has connected Apple Health
    /// in Settings: an automatic run waits for Health to have been asked about every mapped type.
    ///
    /// Called wherever the journal may have changed — the app coming to the foreground, an add, an
    /// edit, a delete, a restore, an erase — because `reload()` is already the point every one of those
    /// goes through. That is also why there is no timer: a queue that changed is delivered as it
    /// changes, and a retry that is not due yet is left to the next foreground rather than polled.
    private func deliverToHealthKit(now: Date = Date()) {
        Task { await healthKitDeliveryStatus.run(now: now, automatic: true) }
        Task {
            await services.relayDelivery.run(now: now)
            services.relayConnectionModel.refresh()
        }
    }
}

/// Shown when a store file cannot be opened at all.
struct StartupFailureView: View {
    /// What to do next, always shown. The technical text below it varies and is only for support.
    static let guidance = "Tap Try again. If it keeps failing, quit the app and open it again; if that fails too, reinstall the app."

    /// The error text, shown small under the guidance.
    let message: String?
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("The app's storage could not be opened.").font(.headline)
            Text(Self.guidance)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Try again", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

/// A product editor opened from the Library, shown as its own sheet.
struct LibraryProductEditor: Identifiable {
    let id = UUID()
    let model: CustomProductEditorViewModel
}

/// The Library's product editor sheet. It observes the model, so the swipe-dismiss lock follows typed input as it changes.
private struct LibraryProductEditorSheet: View {
    @ObservedObject var model: CustomProductEditorViewModel
    let sharing: CustomProductSharingModel?
    let onSaved: (CustomProductRevision, Bool) -> Void

    var body: some View {
        NavigationStack {
            CustomProductEditorView(model: model, sharing: sharing, onSaved: onSaved)
        }
        // Typed input is not lost to a swipe-down; the form's Cancel asks first.
        .interactiveDismissDisabled(model.hasTypedInput)
    }
}
