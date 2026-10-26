//
//  ExperienceDesignerView.swift
//  Maqr
//

import DesignerFoundation
import ExperienceModel
import GuestExperience
import MaqrDashboard
import SwiftUI

/// The experience designer, composing sections (Phase 3 of
/// docs/architecture/composable-experiences.md in maqr-server).
///
/// The steps are derived from the document: Welcome (identity), Sections
/// (add, reorder, hide, remove), Style (theme and layout), one step per
/// section in document order, then Review. Each section's form is its
/// manifest's; the preview is the guest engine itself, drawing the document
/// as it is typed. Saves are whole documents through `POST` / `PUT
/// /api/experiences`.
struct ExperienceDesignerView: View {
    /// What the designer opens on.
    enum Seed: Hashable {
        /// A template, chosen first.
        case new
        /// A copy of someone's experience: everything but its id and its
        /// accounts, so saving makes a new experience.
        case remix(uuid: String)
        /// One of your own, which saving updates.
        case edit(uuid: String)
        /// A template, already chosen.
        case template(code: String)
    }

    let host: ExperienceDesignerHost
    var seed: Seed = .new
    /// Called with the uuid each time the experience is saved.
    var onSaved: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var draft: CompositionDraft?
    @State private var loadFailure: String?
    @State private var isLoading = false

    init(host: ExperienceDesignerHost, seed: Seed = .new, onSaved: @escaping (String) -> Void = { _ in }) {
        self.host = host
        self.seed = seed
        self.onSaved = onSaved
        // Before the first render: the Style step and the preview ask for the
        // font catalogue while drawing, and that request must reach the host.
        host.install()
    }

    var body: some View {
        Group {
            if let draft {
                // Its own navigation stack, beside the canvas rather than
                // around it.
                DesignerEditor(draft: draft, host: host, onSaved: onSaved, close: { dismiss() })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                NavigationStack { opening }
            }
        }
        .tint(.maqrAccent)
        .task { await open() }
    }

    /// What shows before there is a draft: the templates, or why it couldn't open.
    private var opening: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadFailure {
                ContentUnavailableView {
                    Label("Couldn't open this", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadFailure)
                } actions: {
                    Button("Try again") { Task { await open() } }.buttonStyle(.borderedProminent)
                }
            } else {
                TemplatePicker(host: host) { template in Task { await start(template) } }
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
            }
        }
    }

    private func open() async {
        guard draft == nil else { return }
        let uuid: String
        switch seed {
        case .new: return
        case .template(let code):
            isLoading = true
            let template = (try? await host.templates())?.first { $0.code == code }
            await start(template ?? TemplateSummary(code: code, name: code))
            return
        case .remix(let id), .edit(let id): uuid = id
        }
        isLoading = true
        loadFailure = nil
        defer { isLoading = false }
        do {
            let envelope = try await host.open(uuid)
            if case .edit = seed {
                guard envelope.canEdit else {
                    loadFailure = String(localized: "You can't edit this experience.")
                    return
                }
                let document = JSONValue.parse(envelope.documentJSON) ?? .null
                withAnimation(.smooth) {
                    draft = CompositionDraft(document: document, templateCode: envelope.templateCode, category: envelope.category, uuid: envelope.uuid)
                }
            } else {
                withAnimation(.smooth) {
                    draft = .starting(json: envelope.documentJSON, templateCode: envelope.templateCode, category: envelope.category)
                }
            }
        } catch {
            loadFailure = error.localizedDescription
        }
    }

    private func start(_ template: TemplateSummary) async {
        isLoading = true
        loadFailure = nil
        defer { isLoading = false }
        do {
            let json = try await host.templateDocument(template.code)
            withAnimation(.smooth(duration: 0.4)) {
                draft = .starting(json: json, templateCode: template.code, category: template.category)
            }
        } catch {
            loadFailure = error.localizedDescription
        }
    }
}

// MARK: - The editor

/// A step of the designer.
private enum DesignerStep: Hashable {
    case welcome
    case style
    case block(String)
    case sections
    case review
}

private struct DesignerEditor: View {
    @Bindable var draft: CompositionDraft
    let host: ExperienceDesignerHost
    let onSaved: (String) -> Void
    let close: () -> Void

    @State private var step: DesignerStep = .welcome
    @State private var isForward = true
    @State private var message = ""
    @State private var messageIsSuccess = false
    @State private var isSaving = false
    @State private var isPreviewing = false
    @State private var isAdding = false
    @State private var address = ""
    @State private var saves = 0
    @State private var refusals = 0
    @Namespace private var rail

    private var registry: BlockRegistry { GuestEngine.registry }

    private var steps: [DesignerStep] {
        [.welcome, .sections, .style] + draft.blocks.compactMap { $0["id"].string.map(DesignerStep.block) } + [.review]
    }

    private var stepIndex: Int { steps.firstIndex(of: step) ?? 0 }

    var body: some View {
        studio
            .sheet(isPresented: $isPreviewing) { preview }
            .sheet(isPresented: $isAdding) { library }
            .disabled(isSaving)
            .overlay { if isSaving { savingBadge } }
            .animation(.snappy, value: isSaving)
            .animation(.snappy, value: message)
            .animation(.smooth, value: isStudio)
            .sensoryFeedback(.selection, trigger: step)
            .sensoryFeedback(.success, trigger: saves)
            .sensoryFeedback(.warning, trigger: refusals)
            .onChange(of: steps) { _, steps in
                if !steps.contains(step) { step = .sections }
            }
            // Opening iPhone Duo with the page over everything: the page
            // moves into the left half of the book instead.
            .onChange(of: isStudio) { _, isStudio in
                if isStudio { isPreviewing = false }
            }
            #if DEBUG
            .onAppear {
                // `-maqrDesignerStep 7`: open on the seventh step (MaqrApp.swift).
                let index = UserDefaults.standard.integer(forKey: "maqrDesignerStep") - 1
                if steps.indices.contains(index) { step = steps[index] }
            }
            #endif
    }

    // MARK: Studio

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Room for the page beside the form: the inner display of iPhone Duo,
    /// open or folded. The outer display, and other iPhones, show the form
    /// alone with the page a tap away.
    private var isStudio: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }

    @ViewBuilder private var studio: some View {
        if isStudio {
            if #available(iOS 27.1, *) {
                DockedStudio(canvas: canvas, inspector: navigator)
            } else {
                HStack(spacing: 0) {
                    canvas
                    Divider().ignoresSafeArea()
                    navigator
                }
            }
        } else {
            navigator
        }
    }

    /// The form in the designer's navigation stack, with its bars. The canvas
    /// stays outside it: the page draws its own navigation stack, and one
    /// nested in this would push its pages here, over the designer.
    private var navigator: some View {
        NavigationStack {
            inspector
                .navigationTitle(draft.value("identity.title").text.isEmpty ? String(localized: "New experience") : draft.value("identity.title").text)
                .navigationBarTitleDisplayMode(.inline)
                .modifier(DesignerToolbar(
                    step: step, stepIndex: stepIndex, steps: steps, isNew: draft.uuid.isEmpty, title: shortTitle,
                    go: go, save: save, close: close, preview: { isPreviewing = true }, add: { isAdding = true }))
        }
    }

    /// The step's form, under the rail of every step.
    private var inspector: some View {
        Form { content }
            .scrollDismissesKeyboard(.interactively)
            // A fresh form per step, sliding the way the author is going.
            .id(step)
            .transition(.asymmetric(
                insertion: .move(edge: isForward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: isForward ? .leading : .trailing).combined(with: .opacity)))
            // Kept to its pane as it slides, but free to scroll on under the
            // bars at its edges.
            .mask { Rectangle().ignoresSafeArea() }
            .safeAreaInset(edge: .top, spacing: 0) { stepRail }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !message.isEmpty { messageBanner.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            // The form's ground runs on under the bars, its rows stay clear.
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    /// The guest page as the author edits it, opened on this step's section.
    private var canvas: some View {
        DesignerCanvas(
            experience: GuestExperience(composition: draft.composition, uuid: draft.uuid, canEdit: true),
            focus: focus,
            title: shortTitle(step),
            symbol: stepSymbol(step),
            onPage: { id in
                // The home screen is every step that isn't a section's.
                guard !id.isEmpty, steps.contains(.block(id)) else { return }
                go(to: .block(id))
            },
            expand: { isPreviewing = true })
    }

    /// The section this step is about, as a link's fragment.
    private var focus: String {
        if case .block(let id) = step { draft.composition.block(id: id)?.anchor ?? "" } else { "" }
    }

    private func stepSymbol(_ step: DesignerStep) -> String {
        switch step {
        case .welcome: "hand.wave"
        case .style: "paintpalette"
        case .block(let id): symbol(id)
        case .sections: "square.stack.3d.up"
        case .review: "checkmark.seal"
        }
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: welcomeStep
        case .style: styleStep
        case .block(let id): blockStep(id)
        case .sections: sectionsStep
        case .review: reviewStep
        }
    }

    private func heading(_ title: String, _ summary: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Step \(stepIndex + 1) of \(steps.count)")
                    .font(.app(.caption).weight(.semibold)).foregroundStyle(.tint).textCase(.uppercase)
                Text(title).font(.app(.title2).bold())
                if !summary.isEmpty { Text(summary).font(.app(.subheadline)).foregroundStyle(.secondary) }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 0, trailing: 8))
        }
    }

    private func fields(_ title: String, footer: String = "", _ fields: [BlockField]) -> some View {
        Section {
            ForEach(fields, id: \.path) { field in
                FieldRow(field: field, value: draft.value(field.path), set: { draft.set(field.path, $0) }, host: host)
            }
        } header: {
            Text(title)
        } footer: {
            if !footer.isEmpty { Text(footer) }
        }
    }

    @ViewBuilder private var welcomeStep: some View {
        heading(String(localized: "Welcome"), String(localized: "The name, the line under it and the pictures guests see first."))
        Section {
            RichTextEditorField(
                label: String(localized: "Name"), placeholder: String(localized: "Esther & Jide"), field: "brandName",
                text: text("identity.title"), format: textFormat("theme.typography.styles.title", field: "brandName"))
            RichTextEditorField(
                label: String(localized: "Welcome message"), placeholder: String(localized: "Saturday 12 June · Lagos"),
                isMultiline: true, field: "landingPageText",
                text: text("identity.subtitle"), format: textFormat("theme.typography.styles.subtitle", field: "landingPageText"))
            FieldRow(
                field: BlockField(path: "identity.when", label: String(localized: "Date"), type: "date",
                                  hint: String(localized: "Optional. What makes it an event: the dashboard counts down to it.")),
                value: draft.value("identity.when"), set: { draft.set("identity.when", $0) }, host: host)
        } header: {
            Text("Welcome")
        }
        fields(String(localized: "Pictures"), [
            BlockField(path: "identity.banner", label: String(localized: "Banner"), type: "image"),
            BlockField(path: "identity.logo", label: String(localized: "Portrait or logo"), type: "image"),
            BlockField(path: "identity.bannerVideo", label: String(localized: "Banner video"), type: "url",
                       hint: String(localized: "Optional. A YouTube link played from the banner."), placeholder: "https://youtu.be/…"),
        ])
        fields(String(localized: "Contact & links"), [
            BlockField(path: "identity.contact.email", label: String(localized: "Email"), type: "email"),
            BlockField(path: "identity.contact.phone", label: String(localized: "Phone"), type: "tel"),
            BlockField(path: "identity.links.instagram", label: "Instagram", type: "text", placeholder: "@handle"),
            BlockField(path: "identity.links.x", label: "X", type: "text", placeholder: "@handle"),
            BlockField(path: "identity.links.tiktok", label: "TikTok", type: "text", placeholder: "@handle"),
            BlockField(path: "identity.links.facebook", label: "Facebook", type: "text"),
            BlockField(path: "identity.links.website", label: String(localized: "Website"), type: "url"),
            BlockField(path: "identity.links.websiteLabel", label: String(localized: "Website label"), type: "text"),
        ])
    }

    @ViewBuilder private var styleStep: some View {
        heading(String(localized: "Style"), String(localized: "How the page is laid out, and its colours and type."))
        fields(String(localized: "Layout"), [
            BlockField(path: "layout.kind", label: String(localized: "Layout"), type: "choice", options: [
                BlockOption(value: "hub", label: String(localized: "Home screen with tiles")),
                BlockOption(value: "scroll", label: String(localized: "One long page")),
                BlockOption(value: "tabs", label: String(localized: "Tabs along the bottom")),
            ]),
        ] + (draft.layoutKind == "tabs" ? [
            BlockField(path: "layout.start", label: String(localized: "Start button"), type: "text",
                       hint: String(localized: "Optional. A button on the welcome tab that opens the first section."),
                       placeholder: String(localized: "Get started")),
        ] : []) + [
            BlockField(path: "theme.surface", label: String(localized: "Surface"), type: "choice", options: [
                BlockOption(value: "glass-dark", label: String(localized: "Dark glass")),
                BlockOption(value: "card-light", label: String(localized: "Light cards")),
            ]),
        ])
        fields(String(localized: "Colours"), [
            BlockField(path: "theme.palette.primary", label: String(localized: "Main colour"), type: "color"),
            BlockField(path: "theme.palette.secondary", label: String(localized: "Second colour"), type: "color"),
            BlockField(path: "theme.palette.accent", label: String(localized: "Accent"), type: "color"),
        ])
        fields(String(localized: "Background"), [
            BlockField(path: "theme.background.mode", label: String(localized: "Background"), type: "choice", options: [
                BlockOption(value: "none", label: String(localized: "The surface's own")),
                BlockOption(value: "solid", label: String(localized: "Colour")),
                BlockOption(value: "gradient", label: String(localized: "Gradient")),
                BlockOption(value: "image", label: String(localized: "Picture")),
            ]),
            BlockField(path: "theme.background.color1", label: String(localized: "First colour"), type: "color"),
            BlockField(path: "theme.background.color2", label: String(localized: "Second colour"), type: "color"),
            BlockField(path: "theme.background.image", label: String(localized: "Picture"), type: "image"),
        ])
        fields(String(localized: "Type"), [
            BlockField(path: "theme.typography.display", label: String(localized: "Typeface"), type: "font"),
        ])
    }

    /// A text field's words in the draft; empty stores no value.
    private func text(_ path: String) -> SwiftUI.Binding<String> {
        SwiftUI.Binding(get: { draft.value(path).text }, set: { draft.setText(path, $0) })
    }

    /// A text style — `TextStyle` in shared/text_style.ts — as the rich-text
    /// field edits it whole; nothing set stores no value.
    private func textFormat(_ path: String, field: String) -> SwiftUI.Binding<TextFormat> {
        SwiftUI.Binding(
            get: { TextFormat(json: draft.value(path).object ?? JSONObject()).validated(in: .forField(field)) },
            set: { draft.set(path, $0.jsonValue) })
    }

    @ViewBuilder private func blockStep(_ id: String) -> some View {
        let kind = draft.blockValue(id, "kind").text
        if let manifest = registry.manifest(kind) {
            heading(sectionTitle(id), manifest.summary)
            ForEach(Array(manifest.form.enumerated()), id: \.offset) { _, group in
                BlockGroupSection(group: group, blockId: id, manifest: manifest, draft: draft, host: host)
            }
            if kind == "gift" { bankAccounts(id) }
        } else {
            heading(sectionTitle(id), String(localized: "This kind of section is edited on the web."))
        }
    }

    /// The gift's accounts — `ownerOnly`, so no manifest form shows them and
    /// no guest's copy of the document holds them.
    @ViewBuilder private func bankAccounts(_ id: String) -> some View {
        ForEach(GiftBank.currencies, id: \.self) { currency in
            Section {
                ForEach(["accountName", "bankName", "accountNumber", "sortCode"], id: \.self) { key in
                    FieldRow(
                        field: BlockField(path: key, label: Self.bankLabel(key), type: key == "accountNumber" || key == "sortCode" ? "tel" : "text"),
                        value: draft.blockValue(id, "props.banks.\(currency).\(key)"),
                        set: { draft.setBlock(id, "props.banks.\(currency).\(key)", $0) }, host: host)
                }
            } header: {
                Text("Bank account · \(currency)")
            } footer: {
                if currency == GiftBank.currencies.last {
                    Text("Shown to guests for a transfer. Only the accounts you fill in appear.")
                }
            }
        }
    }

    private static func bankLabel(_ key: String) -> String {
        switch key {
        case "accountName": String(localized: "Account name")
        case "bankName": String(localized: "Bank")
        case "accountNumber": String(localized: "Account number")
        default: String(localized: "Sort code / routing")
        }
    }

    @ViewBuilder private var sectionsStep: some View {
        heading(String(localized: "Sections"), String(localized: "Add, reorder, hide or remove what the page offers."))
        Section {
            ForEach(draft.blocks.compactMap { $0["id"].string }, id: \.self) { id in
                HStack(spacing: 12) {
                    Image(systemName: symbol(id)).foregroundStyle(.tint).frame(width: 24)
                    Text(sectionTitle(id))
                    Spacer()
                    Toggle("Shown", isOn: SwiftUI.Binding(get: { !draft.isHidden(id) }, set: { draft.setHidden(id, !$0) }))
                        .labelsHidden()
                }
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        withAnimation { draft.removeBlock(id) }
                    }
                }
            }
            .onMove { draft.moveBlocks(from: $0, to: $1) }
            Button { isAdding = true } label: { Label("Add a section", systemImage: "plus.circle.fill") }
        } footer: {
            Text("Drag to reorder. A hidden section keeps everything you wrote.")
        }
        .environment(\.editMode, .constant(.active))
    }

    @ViewBuilder private var reviewStep: some View {
        heading(String(localized: "Review"), draft.uuid.isEmpty
            ? String(localized: "Save to create the experience. You can keep editing afterwards.")
            : String(localized: "Save your changes. Guests see them as soon as they're saved."))
        if draft.uuid.isEmpty {
            Section {
                TextField("Optional, e.g. estherandjide", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Address")
            } footer: {
                Text("The end of the link its code opens. Leave empty to get one made for you.")
            }
        }
        Section {
            LabeledContent("Sections", value: "\(draft.composition.sectionTitles(registry: registry).count)")
            ForEach(draft.composition.sectionTitles(registry: registry), id: \.self) { Text($0).foregroundStyle(.secondary) }
        }
        Section {
            Button { save() } label: {
                Label(draft.uuid.isEmpty ? String(localized: "Create experience") : String(localized: "Save changes"), systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: Pieces

    private func sectionTitle(_ id: String) -> String {
        guard let block = draft.composition.block(id: id) else { return "" }
        return draft.composition.title(of: block, registry: registry)
    }

    private func symbol(_ id: String) -> String { draft.composition.block(id: id)?.symbol ?? "square" }

    private func shortTitle(_ step: DesignerStep) -> String {
        switch step {
        case .welcome: String(localized: "Welcome")
        case .style: String(localized: "Style")
        case .block(let id): sectionTitle(id)
        case .sections: String(localized: "Sections")
        case .review: String(localized: "Review")
        }
    }

    private func go(to target: DesignerStep) {
        guard target != step else { return }
        isForward = (steps.firstIndex(of: target) ?? 0) >= stepIndex
        withAnimation(.smooth(duration: 0.35)) { step = target }
    }

    /// Every step as a chip, the current one lit and kept in view, over a
    /// thin bar of how far along the author is.
    private var stepRail: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(steps.enumerated()), id: \.element) { index, item in
                            let isCurrent = item == step
                            Button { go(to: item) } label: {
                                HStack(spacing: 6) {
                                    Text("\(index + 1)")
                                        .font(.app(.caption2).weight(.bold).monospacedDigit())
                                        .frame(width: 18, height: 18)
                                        .background(isCurrent ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.fill.secondary), in: Circle())
                                    Text(shortTitle(item)).font(.app(.subheadline).weight(isCurrent ? .semibold : .regular)).lineLimit(1)
                                }
                                .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
                                .foregroundStyle(isCurrent ? Color.white : .primary)
                                .background {
                                    if isCurrent {
                                        Capsule().fill(.tint).matchedGeometryEffect(id: "current", in: rail)
                                    } else {
                                        Capsule().fill(.fill.tertiary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .id(item)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }
                .onChange(of: step) { _, step in withAnimation(.smooth) { proxy.scrollTo(step, anchor: .center) } }
            }
            // A scroll view runs on under the safe area; iPhone Duo's
            // vertical bar is there, and the chips must stop short of it.
            .clipped()
            ProgressView(value: Double(stepIndex + 1), total: Double(max(steps.count, 1)))
                .progressViewStyle(.linear)
                .animation(.smooth, value: stepIndex)
        }
        .background(.bar)
    }

    private var messageBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: messageIsSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(messageIsSuccess ? .green : .orange)
                .symbolEffect(.bounce, value: message)
            Text(message).font(.app(.footnote)).frame(maxWidth: .infinity, alignment: .leading)
            Button { message = "" } label: {
                Image(systemName: "xmark").font(.app(.caption).weight(.bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var savingBadge: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("Saving…").font(.app(.subheadline).weight(.medium))
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    /// The guest page itself, from the document being edited, opened on the
    /// section this step is about.
    private var preview: some View {
        GuestExperienceView(
            experience: GuestExperience(composition: draft.composition, uuid: draft.uuid, canEdit: true),
            focus: focus)
            .overlay(alignment: .topTrailing) {
                Button("Done") { isPreviewing = false }
                    .font(.app(.subheadline).weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.trailing, 16).padding(.top, 10)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
    }

    /// "Add a section": the kinds that fit this layout, less the single ones
    /// already here.
    private var library: some View {
        let existing = draft.blocks.compactMap { $0["kind"].string }
        let offered = registry.library(layout: draft.layoutKind, existingKinds: existing)
        return NavigationStack {
            List(offered, id: \.kind) { manifest in
                Button {
                    let id = draft.addBlock(manifest)
                    isAdding = false
                    go(to: .block(id))
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: Self.symbol(forKind: manifest.kind)).font(.app(.title3)).foregroundStyle(.tint).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(manifest.name).font(.app(.headline)).foregroundStyle(.primary)
                            Text(manifest.summary).font(.app(.subheadline)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Add a section")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isAdding = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private static func symbol(forKind kind: String) -> String {
        var object = JSONObject()
        object["id"] = .string("x")
        object["kind"] = .string(kind)
        return ComposedBlock(.object(object))?.symbol ?? "square"
    }

    // MARK: Saving

    private func save() {
        isSaving = true
        message = ""
        let json = draft.json
        let uuid = draft.uuid
        let chosen = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        Task {
            defer { isSaving = false }
            do {
                let envelope = if !uuid.isEmpty {
                    try await host.save(uuid, json)
                } else {
                    try await host.create(json, draft.templateCode, draft.category, chosen.isEmpty ? nil : chosen)
                }
                draft.adopt(savedUuid: envelope.uuid)
                messageIsSuccess = true
                message = uuid.isEmpty ? String(localized: "Created.") : String(localized: "Saved.")
                saves += 1
                onSaved(envelope.uuid)
            } catch {
                messageIsSuccess = false
                message = String(localized: "Couldn't save: \(error.localizedDescription)")
                refusals += 1
            }
        }
    }
}

// MARK: - iPhone Duo

/// The canvas and the form in an arrangement view, which keeps them either
/// side of iPhone Duo's fold: side by side when it opens like a book, the
/// canvas standing above the form when it folds like a laptop. The form docks
/// on the side the system's vertical toolbar is on, so Back and Next sit
/// beside what they move through.
@available(iOS 27.1, *)
private struct DockedStudio<Page: View, Inspector: View>: View {
    let canvas: Page
    let inspector: Inspector
    @Environment(\.toolbarVerticalEdge) private var toolbarEdge

    var body: some View {
        let formLeads = toolbarEdge == .leading
        ArrangementView {
            if formLeads { inspector } else { canvas }
        } secondary: {
            if formLeads { canvas } else { inspector }
        }
        .arrangementViewStyle(.split)
    }
}

/// Back, Next and the actions around them, in the system's bars — which
/// iPhone Duo stands on their side along the edge of the display when it is
/// closed or open flat, keeping the height for the form.
private struct DesignerToolbar: ViewModifier {
    let step: DesignerStep
    let stepIndex: Int
    let steps: [DesignerStep]
    let isNew: Bool
    let title: (DesignerStep) -> String
    let go: (DesignerStep) -> Void
    let save: () -> Void
    let close: () -> Void
    let preview: () -> Void
    let add: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.toolbar { prioritised }
        } else {
            content.toolbar { classic }
        }
    }

    private var next: DesignerStep? { stepIndex + 1 < steps.count ? steps[stepIndex + 1] : nil }

    private var back: some View {
        Button("Back", systemImage: "chevron.backward") { go(steps[stepIndex - 1]) }
            .disabled(stepIndex == 0)
    }

    private func forward(_ next: DesignerStep) -> some View {
        Button { go(next) } label: {
            Label(String(localized: "Next: \(title(next))"), systemImage: "chevron.forward")
        }
    }

    private var create: some View {
        Button(isNew ? String(localized: "Create") : String(localized: "Save"), systemImage: "checkmark", action: save)
    }

    private var closeItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark", action: close)
        }
    }

    @ToolbarContentBuilder private var classic: some ToolbarContent {
        closeItem
        ToolbarItem(placement: .primaryAction) {
            Button("Preview", systemImage: "iphone", action: preview)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            back
            Spacer()
            if let next { forward(next).buttonStyle(.borderedProminent) } else { create.buttonStyle(.borderedProminent) }
        }
    }

    /// Navigation first and prominent actions after it, as the vertical bar
    /// orders them; Next is the last to overflow, the library and the jump
    /// to any step are always in the overflow menu.
    @available(iOS 27.0, *)
    @ToolbarContentBuilder private var prioritised: some ToolbarContent {
        closeItem
        if !isNew {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                Button("Save", systemImage: "checkmark", action: save).buttonStyle(.glassProminent)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Preview", systemImage: "iphone", action: preview)
        }
        .visibilityPriority(.low)
        ToolbarItem(placement: .bottomBar) { back }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            if let next {
                forward(next).buttonStyle(.glassProminent)
            } else if isNew {
                create.buttonStyle(.glassProminent)
            }
        }
        .visibilityPriority(.high)
        ToolbarOverflowMenu {
            Button("Add a section", systemImage: "plus.square.on.square", action: add)
            Picker(selection: Binding(get: { step }, set: go)) {
                ForEach(Array(steps.enumerated()), id: \.element) { index, item in
                    Text("\(index + 1). \(title(item))").tag(item)
                }
            } label: {
                Label("Go to step", systemImage: "list.number")
            }
            .pickerStyle(.menu)
        }
    }
}

#Preview("Choose a template") {
    ExperienceDesignerView(host: .offline)
}
