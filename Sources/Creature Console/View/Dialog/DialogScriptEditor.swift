import Common
import Foundation
import OSLog
import SwiftData
import SwiftUI

/// Top-level editor for a `DialogScript`. Operates on a local mutable `@State` copy of the
/// script (struct value semantics, mirroring `FixtureEditor`). Server validation runs when the
/// author saves; once the script is saved, the listen / export and render panels appear inline so
/// the author can audition and render without bouncing back through the table.
struct DialogScriptEditor: View {

    /// How the editor was reached, which decides the render affordance.
    enum Mode {
        /// Opened from the Dialogs section to author/render a script. Shows the full render
        /// panel (fresh render with storage/autoplay/title).
        case standalone
        /// Opened from an animation that was already rendered from this script. Shows a
        /// "Re-render in Place" control instead of a fresh-render panel.
        case animationLinked
    }

    private let mode: Mode

    private let logger = Logger(
        subsystem: "io.opsnlops.CreatureConsole", category: "DialogScriptEditor")

    /// `true` until the first successful save in create-new flow, then flipped to `false` so
    /// the preview + render panels light up in place.
    @State private var createNew: Bool
    /// The script as it exists on the server now (after the most recent save). Used for
    /// dirty detection and to decide whether a render can go by `script_id` (provenance).
    @State private var original: DialogScript
    @State private var script: DialogScript

    @State private var isSaving = false
    @State private var savingMessage = ""

    @State private var errorAlert: ErrorAlert?

    @State private var savedBanner: String?

    /// sha256(current turns) learned from the takes lookup; the acceptance-freshness test.
    @State private var currentCacheKey: String? = nil
    @State private var fullDialogMeta: DialogPreviewMetaDTO? = nil
    @State private var previewScope: DialogPreviewScope = .full
    @State private var collapsedTurnIds: Set<UUID> = []
    @State private var outlineExpanded = true

    @Environment(\.dismiss) private var dismiss

    @Query(sort: \CreatureModel.name, order: .forward)
    private var creatures: [CreatureModel]

    /// Only the animations rendered from a dialog script — the provenance-bearing subset.
    /// A whole-table query here meant every SwiftData save anywhere (server log lines arrive
    /// continuously) re-fetched all animation metadata just to answer `hasRenderedAnimation` (#74).
    @Query(filter: #Predicate<AnimationMetadataModel> { $0.sourceScriptId != nil })
    private var scriptRenderedAnimations: [AnimationMetadataModel]

    private let server = CreatureServerClient.shared

    init(createNew: Bool) {
        self.init(draft: .newEmpty())
        _createNew = State(initialValue: createNew)
    }

    /// Opens an unsaved, pre-filled script — e.g. one extracted from a Creature World exchange
    /// (#324). It behaves exactly like Create New: the first save creates it on the server.
    init(draft: DialogScript) {
        let sanitized = draft.sanitizedForSpeech
        self.mode = .standalone
        _createNew = State(initialValue: true)
        _original = State(initialValue: sanitized)
        _script = State(initialValue: sanitized)
    }

    init(existing: DialogScript, mode: Mode = .standalone) {
        let sanitized = existing.sanitizedForSpeech
        self.mode = mode
        _createNew = State(initialValue: false)
        _original = State(initialValue: existing)
        _script = State(initialValue: sanitized)
        _savedBanner = State(
            initialValue: sanitized == existing ? nil : "Cleaned pasted text — save to continue")
    }

    /// True when the in-memory script differs from the last-saved server copy.
    private var isDirty: Bool { script != original }

    /// Pass a script id to the render panel only when the saved server copy matches what's on
    /// screen, so render-by-id provenance can't capture stale turns.
    private var renderScriptId: DialogScriptIdentifier? {
        (!createNew && !isDirty) ? original.id : nil
    }

    /// The turns as the preview cache sees them.
    ///
    /// This used to map each turn to a `creatureId\0text` string, because a turn's client-only
    /// `id` is minted fresh whenever the server sends the canonical script back and the
    /// synthesized `Equatable` counted it — so comparing turns directly reported a change on
    /// every refresh. `DialogScriptTurn` now compares on wire content (console#87), which is
    /// exactly what this needs, so the turns can speak for themselves.
    private var turnContent: [DialogScriptTurn] {
        script.turns
    }

    private var canAddTurn: Bool { script.turns.count < DialogLimits.maxTurns }

    /// Whether the saved script's accepted voice matches the current turns — the render
    /// precondition. Freshness resolves from the takes lookup's cache key.
    private var acceptedVoiceFreshness: DialogVoiceFreshness {
        original.acceptedVoice?.freshness(forCacheKey: currentCacheKey) ?? .stale
    }

    /// Whether a render or composition may go ahead on the accepted voice: fresh, or unknown
    /// (no cached takes to learn the key from — the server judges). Never stale.
    private var hasFreshAcceptedVoice: Bool {
        original.acceptedVoice != nil && acceptedVoiceFreshness.mayProceed
    }

    /// Whether any rendered animation points back at this script — drives the takes panel's
    /// empty-state copy for scripts whose takes aged out but whose renders live on.
    private var hasRenderedAnimation: Bool {
        let scriptID = original.id.uuidString.lowercased()
        return scriptRenderedAnimations.contains { $0.sourceScriptId?.lowercased() == scriptID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                detailsSection
                turnsSection
                // The stage is part of authoring the scene, not a render option: it decides
                // whether the cast looks at each other, and it's saved with the script.
                StageBindingPanel(
                    stageId: $script.stageId,
                    speakingCreatureIDs: script.turns.map(\.creatureId),
                    creatureName: creatureName(for:)
                )
                // Keep the voice workflow visible while authoring, but the panel requires the
                // current turns to be saved before it will generate or accept a take. Music
                // and final render additionally require an exact accepted full-dialog take.
                if !script.turns.isEmpty {
                    DialogPreviewPanel(
                        turns: script.turns, title: script.title,
                        scope: $previewScope,
                        fullDialogMeta: $fullDialogMeta,
                        currentCacheKey: $currentCacheKey,
                        // renderScriptId, not just the saved id: the server rejects accepting
                        // against turns it hasn't seen (its cache-key check compares the
                        // SAVED script), so a dirty editor must disable Accept the same way
                        // it disables Render — with "save first" as the stated fix.
                        scriptId: renderScriptId,
                        acceptedVoice: original.acceptedVoice,
                        hasExistingRender: hasRenderedAnimation,
                        stageId: script.stageId
                    ) { canonical in
                        // Acceptance is a server-side field mutation, like music promotion.
                        // Merge only the voice + timestamps so a response landing after a
                        // local edit can't clobber turns still being authored.
                        var updatedOriginal = original
                        updatedOriginal.acceptedVoice = canonical.acceptedVoice
                        updatedOriginal.createdAt = canonical.createdAt
                        updatedOriginal.updatedAt = canonical.updatedAt
                        original = updatedOriginal

                        var updatedScript = script
                        updatedScript.acceptedVoice = canonical.acceptedVoice
                        updatedScript.createdAt = canonical.createdAt
                        updatedScript.updatedAt = canonical.updatedAt
                        script = updatedScript
                        persistLocalScript(updatedScript)
                    }
                    MusicCreationView(
                        subject: MusicSubject(
                            scriptId: renderScriptId,
                            title: script.title,
                            acceptedVoice: original.acceptedVoice,
                            voiceFreshness: acceptedVoiceFreshness,
                            backgroundMusic: original.backgroundMusic,
                            hasUnsavedChanges: createNew || isDirty,
                            // Only the accepted take's length is the music's length; an
                            // auditioned partial take must not size it.
                            dialogDurationMilliseconds: fullDialogMeta.flatMap {
                                $0.generationId == original.acceptedVoice?.generationId
                                    ? Int64($0.durationSeconds * 1_000) : nil
                            })
                    ) { canonical in
                        // Music removal is a server-side field mutation. Merge only that
                        // field so a response that arrives after a local edit cannot erase
                        // title, notes, or turns that are still being authored.
                        var updatedOriginal = original
                        updatedOriginal.backgroundMusic = canonical.backgroundMusic
                        updatedOriginal.createdAt = canonical.createdAt
                        updatedOriginal.updatedAt = canonical.updatedAt
                        original = updatedOriginal

                        var updatedScript = script
                        updatedScript.backgroundMusic = canonical.backgroundMusic
                        updatedScript.createdAt = canonical.createdAt
                        updatedScript.updatedAt = canonical.updatedAt
                        script = updatedScript
                        persistLocalScript(updatedScript)
                    } onMusicUpdated: { music in
                        var updated = original
                        updated.backgroundMusic = music
                        original = updated
                        var localScript = script
                        localScript.backgroundMusic = music
                        script = localScript
                        persistLocalScript(localScript)
                    }
                    switch mode {
                    case .standalone:
                        DialogRenderPanel(
                            scriptId: renderScriptId,
                            turns: script.turns,
                            acceptedVoice: original.acceptedVoice,
                            currentCacheKey: currentCacheKey,
                            defaultTitle: script.title,
                            backgroundMusic: original.backgroundMusic,
                            // The *live* stage, not the saved one. Rendering is only possible
                            // once the script is saved (renderScriptId gates on !isDirty), at
                            // which point live == saved — so this is always what the render
                            // will actually use, and it never contradicts the picker above.
                            scriptStageId: script.stageId)
                    case .animationLinked:
                        // This script already has a rendered animation; offer an in-place
                        // re-render instead of a fresh one. Requires a saved (non-dirty) script
                        // so the re-render picks up the latest turns server-side.
                        if !createNew {
                            DialogRerenderButton(
                                scriptId: original.id,
                                title: script.title,
                                disabled: isDirty || !hasFreshAcceptedVoice,
                                disabledHint: isDirty
                                    ? "Save your edits first so the re-render includes them."
                                    : (!hasFreshAcceptedVoice
                                        ? "Accept a voice take first — renders only use audited voices."
                                        : nil)
                            )
                        }
                    }
                }
                Spacer(minLength: 40)
            }
            .padding()
        }
        .navigationTitle(
            createNew ? "New Dialog" : (script.title.isEmpty ? "Dialog" : script.title)
        )
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: save) {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .disabled(isSaving || !canSave)
            }
            ToolbarItem(placement: .secondaryAction) {
                // Copies what's on screen, saved or not — it's for pasting into a video script.
                Button {
                    Pasteboard.copy(script.markdown(creatureName: creatureName(for:)))
                    savedBanner = "Copied as Markdown"
                } label: {
                    Label("Copy Dialog Text to Clipboard", systemImage: "doc.richtext")
                }
                .disabled(script.turns.isEmpty)
            }
            if !createNew {
                ToolbarItem(placement: .secondaryAction) {
                    Button(role: .destructive, action: deleteScript) {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .errorAlert($errorAlert)
        .overlay(alignment: .top) {
            if isSaving {
                Text(savingMessage)
                    .font(.title3)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .statusBanner($savedBanner, duration: .seconds(2), alignment: .top)
        .onChange(of: turnContent) { _, _ in
            // The preview cache key is sha256(turns); a turn change moves everything to a new
            // key. The acceptance itself stays put on the script and reads as stale.
            if fullDialogMeta != nil || currentCacheKey != nil {
                fullDialogMeta = nil
                currentCacheKey = nil
            }
        }
    }

    // MARK: - Sections

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("1. Script").font(.title2.bold())
            HStack(alignment: .firstTextBaseline) {
                Text("Title").font(.title3).frame(width: 80, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("Scene title", text: $script.title)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                    LengthLimitLabel(text: script.title, limit: DialogLimits.maxTitle)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Notes").font(.title3).foregroundStyle(.secondary)
                // TextEditor is greedy: offered unbounded height (a VStack in a ScrollView),
                // it fills the window instead of hugging its text. The old GlassEffectContainer
                // happened to bound the proposal; now the cap must be explicit. Longer notes
                // scroll inside the editor.
                TextEditor(text: $script.notes)
                    .font(.title3)
                    .frame(minHeight: 90, maxHeight: 160)
                    .contentMargins(16, for: .scrollContent)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8).stroke(.quaternary)
                    )
                LengthLimitLabel(text: script.notes, limit: DialogLimits.maxNotes)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(20)
        .panelCard()
    }

    private var turnsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Turns").font(.title2.bold())
                Spacer()
                if !script.turns.isEmpty {
                    Button(
                        collapsedTurnIds.count == script.turns.count ? "Expand All" : "Collapse All"
                    ) {
                        if collapsedTurnIds.count == script.turns.count {
                            collapsedTurnIds.removeAll()
                        } else {
                            collapsedTurnIds = Set(script.turns.map(\.id))
                        }
                    }
                    .buttonStyle(.borderless)
                }
                Text("\(script.turns.count)/\(DialogLimits.maxTurns)")
                    .font(.subheadline)
                    .foregroundStyle(script.turns.count > DialogLimits.maxTurns ? .red : .secondary)
            }

            if !script.turns.isEmpty {
                DisclosureGroup("Scene Outline", isExpanded: $outlineExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(script.turns.enumerated()), id: \.element.id) { index, turn in
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 24, alignment: .trailing)
                                Text(creatureName(for: turn.creatureId))
                                    .font(.caption.bold())
                                    .frame(width: 110, alignment: .leading)
                                Text(turn.text.isEmpty ? "Empty turn" : turn.text)
                                    .font(.caption)
                                    .foregroundStyle(turn.text.isEmpty ? .tertiary : .secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.headline)
            }

            if script.turns.isEmpty {
                Text(
                    "Add a turn for each line of dialog. Order matters — it's both the speaking order and the order the voices react to one another. You can include ElevenLabs tags like [excited] or [whispering] in the text."
                )
                .font(.body)
                .foregroundStyle(.secondary)
            }

            ForEach($script.turns) { $turn in
                let id = turn.id
                let index = script.turns.firstIndex(where: { $0.id == id }) ?? 0
                DialogTurnRow(
                    turn: $turn,
                    index: index,
                    turnCount: script.turns.count,
                    isCollapsed: collapsedTurnIds.contains(id),
                    creatures: creatures,
                    onPreview: { previewScope = .turn(index) },
                    onToggleCollapsed: {
                        if collapsedTurnIds.contains(id) {
                            collapsedTurnIds.remove(id)
                        } else {
                            collapsedTurnIds.insert(id)
                        }
                    },
                    onMoveUp: { moveTurn(id: id, by: -1) },
                    onMoveDown: { moveTurn(id: id, by: 1) },
                    onRemove: { removeTurn(id: id) }
                )
                .equatable()
            }

            Button {
                addTurn()
            } label: {
                Label("Add Turn", systemImage: "plus.circle")
            }
            .disabled(!canAddTurn)
        }
        .padding(20)
        .panelCard()
    }

    private func creatureName(for id: CreatureIdentifier) -> String {
        creatures.first(where: { $0.id == id })?.name
            ?? (id.isEmpty ? "No creature" : "Unknown")
    }

    // MARK: - Derived

    /// The size limits are shared with Common (`DialogScript.limitProblem`), which measures text
    /// in UTF-8 bytes the way the server does. This gates the Save button on every keystroke, so
    /// it checks the text as typed; `save()` checks again after speech cleanup, which can lengthen
    /// it (an ellipsis character becomes three dots).
    private var localLimitProblem: String? {
        script.limitProblem
    }

    private var canSave: Bool { localLimitProblem == nil }

    // MARK: - Turn mutations

    private func addTurn() {
        guard canAddTurn else { return }
        // Default to the previous turn's creature so authors can keep typing a back-and-forth.
        let defaultCreature = script.turns.last?.creatureId ?? creatures.first?.id ?? ""
        script.turns.append(DialogScriptTurn(creatureId: defaultCreature, text: ""))
    }

    private func removeTurn(id: UUID) {
        script.turns.removeAll { $0.id == id }
    }

    private func moveTurn(id: UUID, by offset: Int) {
        guard let index = script.turns.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard target >= 0, target < script.turns.count else { return }
        script.turns.swapAt(index, target)
    }

    // MARK: - Save / delete

    private func save() {
        let sanitized = script.sanitizedForSpeech
        if let problem = sanitized.limitProblem {
            showError(title: "Cannot Save", message: problem)
            return
        }
        let didCleanSpeechText = sanitized != script
        if didCleanSpeechText {
            script = sanitized
        }
        let toSave = sanitized
        let isCreating = createNew
        isSaving = true
        savingMessage = "Validating dialog…"
        Task {
            let validationResult = await server.validateDialogScript(toSave)
            switch validationResult {
            case .success(let validation):
                guard validation.valid else {
                    logger.warning(
                        "dialog validation rejected: \(validation.errorMessages.joined(separator: "; "), privacy: .public)"
                    )
                    await MainActor.run {
                        isSaving = false
                        let message =
                            validation.errorMessages.isEmpty
                            ? "The server rejected this dialog."
                            : validation.errorMessages.joined(separator: "\n")
                        showError(title: "Cannot Save", message: message)
                    }
                    return
                }
            case .failure(let error):
                logger.error(
                    "dialog validation failed: \(ServerError.detailedMessage(from: error), privacy: .public)"
                )
                await MainActor.run {
                    isSaving = false
                    showError(
                        title: "Validation Failed",
                        message: ServerError.detailedMessage(from: error))
                }
                return
            }

            await MainActor.run {
                savingMessage = isCreating ? "Creating dialog…" : "Saving dialog…"
            }
            let result =
                isCreating
                ? await server.createDialogScript(toSave)
                : await server.updateDialogScript(toSave)
            await MainActor.run {
                isSaving = false
                switch result {
                case .success(let saved):
                    logger.info(
                        "\(isCreating ? "created" : "updated", privacy: .public) dialog script \(saved.id.uuidString.lowercased(), privacy: .public) (\(saved.turns.count) turns)"
                    )
                    // Keep a newer local edit if the author continued typing while the request
                    // was in flight. The server response still becomes the saved baseline and
                    // supplies the canonical id/timestamps/server-managed music field.
                    let hasNewerLocalEdits = script != toSave
                    original = saved
                    createNew = false
                    if hasNewerLocalEdits {
                        var preserved = script
                        preserved.id = saved.id
                        preserved.createdAt = saved.createdAt
                        preserved.updatedAt = saved.updatedAt
                        preserved.backgroundMusic = saved.backgroundMusic
                        preserved.acceptedVoice = saved.acceptedVoice
                        script = preserved
                        savedBanner = "Saved; newer edits remain unsaved"
                    } else {
                        script = saved
                        savedBanner = didCleanSpeechText ? "Cleaned pasted text and saved" : "Saved"
                    }
                    persistLocalScript(saved)
                case .failure(let error):
                    let detailed = ServerError.detailedMessage(from: error)
                    logger.error("dialog save failed: \(detailed, privacy: .public)")
                    showError(title: "Save Failed", message: detailed)
                }
            }
        }
    }

    private func deleteScript() {
        let id = original.id
        isSaving = true
        savingMessage = "Deleting dialog…"
        Task {
            let result = await server.deleteDialogScript(id: id)
            await MainActor.run {
                isSaving = false
                switch result {
                case .success(let message):
                    logger.info("dialog script deleted: \(message)")
                    dismiss()
                case .failure(let error):
                    showError(
                        title: "Delete Failed", message: ServerError.detailedMessage(from: error))
                }
            }
        }
    }

    private func showError(title: String, message: String) {
        errorAlert = ErrorAlert(title: title, message: message)
    }

    /// Keep the list view's SwiftData projection current immediately after a successful
    /// mutation. The server websocket remains the authoritative invalidation path; this local
    /// upsert only avoids making the editor wait for a redundant list GET to reflect its own
    /// change.
    private func persistLocalScript(_ script: DialogScript) {
        Task {
            do {
                let container = await SwiftDataStore.shared.container()
                let importer = DialogScriptImporter(modelContainer: container)
                try await importer.upsertBatch([script])
            } catch {
                logger.error(
                    "Could not update local dialog cache: \(error.localizedDescription)")
                await AppState.shared.postNotice(
                    "Dialog saved, but the local dialog list could not be updated: \(error.localizedDescription)"
                )
            }
        }
    }
}

/// One turn's editing card, split out of the editor with an `Equatable` gate so a keystroke in
/// one turn re-renders only that row. Before this, every character typed rebuilt every glass
/// panel and TextEditor in the editor (#74). Anything a closure captures that can change while
/// the row's inputs stay equal must be part of `==` — otherwise a skipped render keeps a stale
/// closure.
private struct DialogTurnRow: View, @MainActor Equatable {
    @Binding var turn: DialogScriptTurn
    let index: Int
    let turnCount: Int
    let isCollapsed: Bool
    let creatures: [CreatureModel]
    let onPreview: () -> Void
    let onToggleCollapsed: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        // Creatures compare by identity: SwiftData hands the same model instances back across
        // fetches, and Observation tracks in-place renames because the body reads `.name`.
        lhs.turn == rhs.turn && lhs.index == rhs.index && lhs.turnCount == rhs.turnCount
            && lhs.isCollapsed == rhs.isCollapsed
            && lhs.creatures.count == rhs.creatures.count
            && zip(lhs.creatures, rhs.creatures).allSatisfy { $0 === $1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Turn \(index + 1)").font(.title3.bold())
                Spacer()
                creaturePicker
                Button(action: onPreview) {
                    Label("Preview This Turn", systemImage: "play.circle")
                }
                .buttonStyle(.borderless)
                .help("Switch the voice panel to a partial preview of this turn")
                Button(action: onToggleCollapsed) {
                    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                }
                .buttonStyle(.borderless)
                Button(action: onMoveUp) {
                    Image(systemName: "arrow.up")
                }
                .disabled(index == 0)
                .buttonStyle(.borderless)
                Button(action: onMoveDown) {
                    Image(systemName: "arrow.down")
                }
                .disabled(index == turnCount - 1)
                .buttonStyle(.borderless)
                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }

            if isCollapsed {
                Text(turn.text.isEmpty ? "Empty turn" : turn.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                // Same explicit cap as the notes editor: without it each expanded turn's
                // TextEditor stretches to the full window height.
                TextEditor(text: $turn.text)
                    .font(.title3)
                    .frame(minHeight: 88, maxHeight: 200)
                    .contentMargins(16, for: .scrollContent)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))

                LengthLimitLabel(text: turn.text, limit: DialogLimits.maxTurnText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(16)
        .panelCard(cornerRadius: 10)
    }

    private var creaturePicker: some View {
        Picker("Creature", selection: $turn.creatureId) {
            Text("Select creature…").tag("")
            ForEach(creatures) { creature in
                Text(creature.name).tag(creature.id)
            }
            // Preserve an unknown / missing creature id so editing doesn't silently drop it.
            if !turn.creatureId.isEmpty,
                !creatures.contains(where: { $0.id == turn.creatureId })
            {
                Text("Unknown (\(turn.creatureId.prefix(8)))")
                    .tag(turn.creatureId)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 220)
    }
}

/// "used/limit" under a text field, in UTF-8 bytes — the unit the server's limits are in — so an
/// emoji visibly costs more than a letter and the counter turns red exactly when Save would fail.
private struct LengthLimitLabel: View {
    let text: String
    let limit: Int

    var body: some View {
        let length = DialogLimits.length(of: text)
        Text("\(length)/\(limit) bytes")
            .font(.caption2)
            .foregroundStyle(length > limit ? .red : .secondary)
            .help("Limits count UTF-8 bytes: accented letters and emoji take more than one each.")
    }
}
