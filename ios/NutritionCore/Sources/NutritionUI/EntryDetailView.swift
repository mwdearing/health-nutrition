import NutritionJournal
import SwiftUI

/// One entry, read first: what it is, what it added, where its values came from, where it was sent, and
/// how it was changed. The amounts and the time are always shown and can be edited; only Save and the
/// optional note appear once something has changed.
public struct EntryDetailView: View {
    @ObservedObject var model: EntryDetailViewModel
    private let now: () -> Date
    private let onFinished: () -> Void
    private let onSaved: () -> Void
    /// Called after "Try again" re-armed a delivery, so the host can run a delivery pass for it. The screen
    /// reloads the entry once it returns, so the row shows what the pass decided rather than "Waiting to send".
    private let onRetried: () async -> Void
    private let onRetriedSlow: () async -> Void
    @State private var confirmingDelete = false
    @State private var confirmingClose = false
    /// True once Log again wrote the new entry: the sheet then confirms it and offers only Done.
    @State private var loggedAgain = false

    public init(
        model: EntryDetailViewModel, now: @escaping () -> Date = { Date() }, onFinished: @escaping () -> Void,
        onSaved: @escaping () -> Void = {}, onRetried: @escaping () async -> Void = {},
        onRetriedSlow: @escaping () async -> Void = {}
    ) {
        self.model = model
        self.now = now
        self.onFinished = onFinished
        self.onSaved = onSaved
        self.onRetried = onRetried
        self.onRetriedSlow = onRetriedSlow
    }

    public var body: some View {
        Group {
            if model.isDeleted {
                EmptyState(
                    title: "Entry", message: "This entry is no longer available.", systemImage: "tray",
                    actionTitle: "Close", action: onFinished)
            } else {
                form
            }
        }
        .navigationTitle("Entry")
        // Closing with unsaved changes asks first, and an interactive swipe-down follows the same rule.
        .interactiveDismissDisabled(model.closeAsksFirst)
        .toolbar {
            // A deleted entry shows its own Close in the empty state, so the toolbar one is left out there.
            if !model.isDeleted {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if model.closeAsksFirst { confirmingClose = true } else { onFinished() }
                    }
                }
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmingClose, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { onFinished() }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isDirty {
                    Button("Save") {
                        if model.saveDrafts(now: now()) {
                            onSaved()
                            onFinished()
                        }
                    }
                    .accessibilityHint("Saves your change")
                }
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if model.delete(now: now()) { onFinished() }
            }
            .accessibilityLabel("Confirm delete")
            Button("Cancel", role: .cancel) {}
                .accessibilityLabel("Cancel delete")
        } message: {
            Text("The entry is hidden and its history is kept.")
        }
        .onAppear { model.load(now: now()) }
    }

    /// The Meal menu's selection. Only a choice the person makes writes; the screen showing the stored meal
    /// does not.
    private var mealSelection: Binding<MealLabel?> {
        Binding(
            get: { model.selectedMeal },
            set: { meal in model.changeMeal(to: meal, now: now()) })
    }

    private var form: some View {
        Form {
            if let message = model.errorMessage {
                Section {
                    InlineNotice(message, tone: .failed)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(TokenColors.page)
            }
            header
            Section {
                ContentCard {
                    VStack(alignment: .leading, spacing: DesignSpacing.m) {
                        ForEach(model.components) { component in
                            amountRow(component)
                        }
                        // The meal is chosen from a menu and each choice is saved at once as a new revision. A
                        // meal this build does not name is shown as written, because a menu cannot show it.
                        HStack {
                            Text("Meal").font(.body).foregroundStyle(TokenColors.textPrimary)
                            Spacer()
                            if model.canChangeMeal {
                                Picker("Meal", selection: mealSelection) {
                                    ForEach(EntryDetailViewModel.mealOptions) { option in
                                        Text(option.title).tag(option.meal)
                                    }
                                }
                                .labelsHidden()
                                .accessibilityHint("Changes the meal this entry was eaten at")
                            } else {
                                Text(model.mealText ?? "Not set")
                                    .font(.body)
                                    .foregroundStyle(TokenColors.textSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        // Bounded to now: nobody has eaten anything in the future, and an entry's time is
                        // something to be corrected backwards. The picker reads the entry's own stored zone.
                        DatePicker("When", selection: $model.occurredAt, in: ...now())
                            .environment(\.timeZone, model.storedTimeZone)
                            .accessibilityLabel("When the entry was eaten")
                            .accessibilityHint("Corrects when this was eaten or drunk")
                        if model.isDirty {
                            DisclosureGroup("Add a note") {
                                LabeledField("Optional note") { focus in
                                    TextField(text: $model.changeReason, prompt: Text("For example, Ate half of it")) {
                                        Text("Optional note")
                                    }
                                    .labelsHidden()
                                    .font(.body)
                                    .focused(focus)
                                }
                            }
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(TokenColors.page)
            }
            if !model.adds.isEmpty {
                Section("This entry adds") {
                    ForEach(model.adds) { row in
                        LabeledContent(row.name, value: row.amountText)
                            .font(.body)
                            .accessibilityLabel(row.name)
                            .accessibilityValue(row.amountText)
                    }
                }
            }
            if model.showsWaterShare {
                Section {
                    Stepper(
                        value: Binding(
                            get: { Double(truncating: (model.waterSharePercent ?? IntakeComponent.defaultDrinkHydrationPercent) as NSDecimalNumber) },
                            set: { model.waterSharePercent = Decimal($0) }),
                        in: 0...100, step: 1
                    ) {
                        Text("Water share \(Int(truncating: (model.waterSharePercent ?? IntakeComponent.defaultDrinkHydrationPercent) as NSDecimalNumber))%")
                    }
                    if model.waterSharePercent == nil {
                        Text("Not counted toward water. Logged before water shares.")
                            .font(.footnote)
                            .foregroundStyle(TokenColors.textSecondary)
                    } else {
                        Text("Counts as \(Int(truncating: (model.waterSharePercent ?? IntakeComponent.defaultDrinkHydrationPercent) as NSDecimalNumber))% water")
                            .font(.footnote)
                            .foregroundStyle(TokenColors.textSecondary)
                    }
                }
            }
            if !model.allValues.isEmpty {
                Section {
                    DisclosureGroup("All \(model.allValues.count) values") {
                        ForEach(otherValues) { row in
                            LabeledContent(row.name, value: row.amountText)
                                .font(.footnote)
                                .accessibilityLabel(row.name)
                                .accessibilityValue(row.amountText)
                        }
                        // The compounds a captured panel printed, shown under their own heading.
                        if !model.additionalNutrients.isEmpty {
                            Text("Also on the label")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TokenColors.textPrimary)
                                .accessibilityLabel("Also on the label")
                            ForEach(model.additionalNutrients) { row in
                                LabeledContent(row.name, value: row.amountText)
                                    .font(.footnote)
                                    .accessibilityLabel(row.name)
                                    .accessibilityValue(row.amountText)
                            }
                        }
                    }
                }
            }
            Section("Where this came from") {
                if let note = model.productUnreadableNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(TokenColors.textSecondary)
                }
                HStack {
                    Text(model.sourceLine)
                        .font(.body)
                        .foregroundStyle(TokenColors.textPrimary)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                ForEach(model.sourceDetailRows) { row in
                    LabeledContent(row.label, value: row.value)
                        .font(.footnote)
                        .accessibilityLabel(row.label)
                        .accessibilityValue(row.value)
                }
            }
            Section("Sent to") {
                ForEach(model.destinations) { row in
                    VStack(alignment: .leading) {
                        HStack {
                            Image(systemName: row.iconName)
                                .foregroundStyle(TokenColors.accent)
                                .accessibilityHidden(true)
                            Text(row.sentToLabel).font(.body).foregroundStyle(TokenColors.textPrimary)
                            Spacer()
                            Text(row.sentToText).font(.subheadline).foregroundStyle(TokenColors.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(row.sentToLabel)
                        .accessibilityValue(row.sentToText)
                        if row.state == .needsAttention {
                            if let reason = row.attentionReason {
                                Text(reason)
                                    .font(.footnote)
                                    .foregroundStyle(TokenColors.textSecondary)
                                    .accessibilityLabel("Why: \(reason)")
                            }
                            if model.canRetry(row) {
                                Button("Try again") {
                                    model.retry(row, now: now())
                                    if model.errorMessage == nil {
                                        Task {
                                            await onRetried()
                                            model.load(now: now())
                                            await onRetriedSlow()
                                            model.load(now: now())
                                        }
                                    }
                                }
                                    .font(.body)
                                    .accessibilityHint("Sends this entry again the next time the app delivers")
                            }
                        }
                    }
                }
            }
            if !model.changes.isEmpty {
                Section("Changes") {
                    ForEach(model.changes) { change in
                        VStack(alignment: .leading, spacing: DesignSpacing.xs) {
                            Text(change.verb).font(.headline).foregroundStyle(TokenColors.textPrimary)
                            Text(change.at, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                                .font(.footnote)
                                .foregroundStyle(TokenColors.textSecondary)
                            if let note = change.note {
                                Text(note).font(.subheadline).foregroundStyle(TokenColors.textSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Section {
                if loggedAgain {
                    // The sheet stays open to confirm the new entry, so a second tap is not a second log.
                    InlineNotice("Logged again", tone: .waiting)
                    Button("Done", action: onFinished).font(.headline)
                } else {
                    Button {
                        if model.repeatEntry(now: now()) != nil { loggedAgain = true }
                    } label: {
                        Text("Log again").font(.headline)
                    }
                    .disabled(!model.canLogAgain)
                    .accessibilityLabel("Log this entry again")
                    .accessibilityHint(model.canLogAgain
                        ? "Adds a new entry with the same amounts at the current time"
                        : "Save your changes first.")
                    LogOnOtherDaysButton(model: model, now: now, onFinished: onFinished)
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Text("Delete entry").font(.headline)
                    }
                    .accessibilityLabel("Delete entry")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(TokenColors.page)
    }

    /// The header: the product's name, its brand when it has one, and a chip for a drink or a supplement.
    private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: DesignSpacing.s) {
                Text(model.productName ?? model.components.first?.name ?? "Entry")
                    .font(.title)
                    .foregroundStyle(TokenColors.textPrimary)
                if let brand = model.brand {
                    Text(brand).font(.subheadline).foregroundStyle(TokenColors.textSecondary)
                }
                if let tag = KindTag(kind: model.kind) {
                    tag
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    /// One stored amount: the name, an editable field in the stored unit, the same amount in the reader's
    /// unit beneath it when there is one, and what is wrong with it when it cannot be saved.
    private func amountRow(_ component: EntryComponentRow) -> some View {
        VStack(alignment: .leading, spacing: DesignSpacing.xs) {
            Text(component.name).font(.headline).foregroundStyle(TokenColors.textPrimary)
            LabeledField("Amount") { focus in
                HStack {
                    TextField(text: draftBinding(component.id), prompt: Text("For example, 150")) {
                        Text("Amount")
                    }
                    .labelsHidden()
                    .font(.body)
                    .entryAmountKeyboard()
                    .focused(focus)
                    .accessibilityLabel("Amount of \(component.name)")
                    Text(component.unit.screenSymbol).font(.body).foregroundStyle(TokenColors.textSecondary)
                }
            }
            // The same amount in the unit the reader chose, shown beside the field that edits the stored one.
            // Saving writes the field back in the stored unit, so this line is a reading and never an edit.
            if let converted = model.convertedText(for: component.id) {
                Text("\(converted) with your unit preference")
                    .font(.footnote)
                    .foregroundStyle(TokenColors.textSecondary)
                    .accessibilityLabel("Shown as \(converted)")
            }
            if component.amountText == "unknown" {
                Text("Amount: \(component.amountText)")
                    .font(.footnote)
                    .foregroundStyle(TokenColors.textSecondary)
                    .accessibilityLabel("Amount of \(component.name)")
                    .accessibilityValue(component.amountText)
            }
            if let message = model.fieldErrors[component.id] {
                Text(message).font(.footnote).foregroundStyle(TokenColors.error)
            }
        }
    }

    /// The label's values that are not already shown under "Also on the label", so no compound is listed twice.
    private var otherValues: [EntryNutrientRow] {
        model.allValues.filter { value in
            !model.additionalNutrients.contains { $0.key == value.key }
        }
    }

    private func draftBinding(_ id: String) -> Binding<String> {
        Binding(get: { model.drafts[id] ?? "" }, set: { model.drafts[id] = $0 })
    }
}

/// The keyboard is only set where the platform has one. This package also builds for macOS, where
/// `keyboardType` does not exist, so it stays behind this one door.
private extension View {
    @ViewBuilder
    func entryAmountKeyboard() -> some View {
        #if os(iOS)
        self.keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}
