import AppKit
import UniformTypeIdentifiers

/// What publishing needs of the app around it.
@MainActor
struct PublishHost {
    let service: CommunityService
    let library: ShaderLibrary
    /// What the screensaver plays now, for "Use Rotation".
    let rotation: () -> [LerpRotationEntry]

    /// This Mac's shaders, installed or not, against the app's own files.
    func shaders() -> PublishShaders {
        let shipped = LerpBundleResources.directories(named: "Shaders") + RepoLocation.searchURLs.reversed()
        return PublishShaders(library.discoverAll(), shipped: LerpShaderFolders(builtIn: shipped).shaders())
    }

    static func stills(_ recipe: RotationThumbnails.Recipe = .init()) -> RotationThumbnails {
        RotationThumbnails(searchURLs: RepoLocation.searchURLs, recipe: recipe,
                           readOnlyDirectories: RotationThumbnails.bundledDirectories()
                               + RotationThumbnails.installedSaverDirectories())
    }
}

/// Publish Collection…, Publish Screensaver…, and changing either later: one
/// sheet over a `PublishDraft`, which is where every rule is.
@MainActor
final class PublishSheet: NSWindowController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private typealias Field = PublishDraft.Field

    private let host: PublishHost
    private let shaders: PublishShaders
    private var draft: PublishDraft

    /// The user's handle and what they have published, once the platform has said.
    private struct Account { var handle: String?; var listed: [Community.ListingID] }
    private var account: Account?
    /// Said by the platform or the compiler, about what the fields held then.
    private var answers: [Field: String] = [:]
    /// Where the user has been. An empty field they have not reached yet is not
    /// a mistake.
    private var visited: Set<Field> = []
    /// The link follows the title until it is edited.
    private var slugFollowsTitle: Bool
    private var sending: Task<Void, Never>? { didSet { refresh() } }

    private let poster = PublishPosterView()
    private var still: (look: LerpRotationEntry, image: CGImage)?
    private let posterStills = PublishHost.stills(.poster)
    private let rowStills = PublishHost.stills()
    private let galleryStills = PublishHost.stills()
    private var pictures: [LerpRotationEntry: NSImage] = [:]

    private let titleField = NSTextField()
    private let summaryField = NSTextField()
    private let slugField = NSTextField()
    private let handleField = NSTextField()
    private let linkPrefix = Chrome.label("")
    private let license = NSPopUpButton()
    private var rows: [Field: NSView] = [:]
    private var notes: [Field: NSTextField] = [:]
    private let coverButton = NSButton()
    private let table = PublishTable()
    private let gallery = RotationGalleryView(frame: .zero, tileSize: RotationTile.size(width: 118))
    private let status = PublishSheet.problemLabel()
    private let submitButton = NSButton()

    // MARK: - Opening

    /// A new collection of `looks`, the first being its cover.
    static func collection(of looks: [LerpRotationEntry], on parent: NSWindow, host: PublishHost) {
        let shaders = host.shaders()
        var draft = PublishDraft(.collection)
        draft.items = PublishDraft.rows(from: looks, in: shaders)
        PublishSheet(draft, shaders: shaders, host: host).begin(on: parent)
    }

    /// A shader of the user's own, as saved.
    static func screensaver(_ name: String, on parent: NSWindow, host: PublishHost) {
        let shaders = host.shaders()
        var draft = PublishDraft(.screensaver)
        draft.items = [.wholeShader(name)]
        draft.title = shaders.title(of: .wholeShader(name))
        draft.slug = PublishDraft.slug(from: draft.title)
        PublishSheet(draft, shaders: shaders, host: host).begin(on: parent)
    }

    /// A listing to change, with the poster it has.
    static func update(_ draft: PublishDraft, poster: CGImage?, shaders: PublishShaders,
                       on parent: NSWindow, host: PublishHost) {
        let sheet = PublishSheet(draft, shaders: shaders, host: host)
        if let poster { sheet.use(poster) }
        sheet.begin(on: parent)
    }

    private init(_ draft: PublishDraft, shaders: PublishShaders, host: PublishHost) {
        self.draft = draft
        self.shaders = shaders
        self.host = host
        slugFollowsTitle = draft.updating == nil
        let size = draft.kind == .collection ? NSSize(width: 1120, height: 720) : NSSize(width: 420, height: 680)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: draft.kind == .collection ? [.titled, .resizable] : [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        if draft.kind == .collection { window.contentMinSize = NSSize(width: 1040, height: 680) }
        super.init(window: window)
        build(in: window)
        fill()
    }

    required init?(coder: NSCoder) { nil }

    /// The closure holds the sheet for as long as it is up. If another is still
    /// going away, AppKit shows this one after it.
    private func begin(on parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window) { [self] _ in
            gallery.preview.stop()
            for stills in [posterStills, rowStills, galleryStills] { stills.cancel() }
        }
        window.makeFirstResponder(titleField)
        itemsChanged()
        // After `itemsChanged` has put the shaders in it: only cards get stills.
        if draft.kind == .collection {
            gallery.populate(using: galleryStills, jobs: RotationThumbnails.jobs(for: shaders.all))
        }
        Task { await connect() }
    }

    // MARK: - Layout

    private func build(in window: NSWindow) {
        for field in [titleField, summaryField, slugField, handleField] {
            field.font = .systemFont(ofSize: 12)
            field.delegate = self
        }
        slugField.setAccessibilityLabel("Link")
        license.removeAllItems()
        license.addItem(withTitle: "Choose…")
        license.addItems(withTitles: PublishDraft.licenses.map(\.title))
        license.target = self
        license.action = #selector(licenseChosen)
        license.font = .systemFont(ofSize: 12)

        poster.onImage = { [weak self] in self?.use($0) }
        poster.onRefusal = { [weak self] in self?.say($0, isError: true) }
        let choose = Chrome.button("Choose Image…", target: self, action: #selector(chooseImage))
        Chrome.configure(coverButton, title: "Use Cover", target: self, action: #selector(useCover))
        let pick = Self.line([choose, coverButton, Chrome.flexible()], .centerY, spacing: 7)

        linkPrefix.setContentHuggingPriority(.required, for: .horizontal)
        slugField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        let posterRow = row(.poster, "Poster", poster)
        poster.heightAnchor.constraint(equalToConstant: 250).isActive = true
        var fields = [
            posterRow, pick, row(.title, "Title", titleField), row(.summary, "Summary", summaryField),
            row(.slug, "Link", Self.line([linkPrefix, slugField], .firstBaseline, spacing: 4)),
            row(.handle, "Handle (permanent)", handleField), row(.license, "License", license),
        ]
        // Above the poster, for the one thing that has no field: the shader.
        if draft.kind == .screensaver {
            let note = Self.problemLabel()
            notes[.items] = note
            fields.insert(note, at: 0)
        }
        let form = Self.column(fields, spacing: 11, inset: 14)
        form.setCustomSpacing(6, after: posterRow)
        let left = NSView()
        form.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(form)
        NSLayoutConstraint.activate([
            left.widthAnchor.constraint(equalToConstant: draft.kind == .collection ? 330 : 420),
            form.topAnchor.constraint(equalTo: left.topAnchor),
            form.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            form.bottomAnchor.constraint(lessThanOrEqualTo: left.bottomAnchor),
        ])

        let body: NSView
        if draft.kind == .collection {
            let columns = NSStackView()
            columns.spacing = 0
            columns.distribution = .fill
            for view in [left, .publishRule(), list(), .publishRule(), gallery] {
                columns.addArrangedSubview(view)
                view.topAnchor.constraint(equalTo: columns.topAnchor).isActive = true
                view.bottomAnchor.constraint(equalTo: columns.bottomAnchor).isActive = true
            }
            gallery.setContentHuggingPriority(.init(1), for: .horizontal)
            body = columns
        } else { body = left }
        body.setContentHuggingPriority(.init(1), for: .vertical)

        Chrome.configure(submitButton, title: "Submit", target: self, action: #selector(submit))
        submitButton.keyEquivalent = "\r"
        let cancel = Chrome.button("Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        status.maximumNumberOfLines = 2
        window.contentView = Chrome.pane([body, Chrome.bar([status, Chrome.flexible(), cancel, submitButton])])
    }

    /// Pinned at both sides, because `.width` alignment leaves some controls at
    /// their own width.
    private static func column(_ views: [NSView], spacing: CGFloat, inset: CGFloat = 0) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        for view in views {
            view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: inset).isActive = true
            view.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -inset).isActive = true
        }
        return stack
    }

    private static func line(_ views: [NSView], _ alignment: NSLayoutConstraint.Attribute,
                             spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.distribution = .fill
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    /// Wraps, and gives way before the window does.
    static func problemLabel() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 11)
        label.textColor = EditorTheme.error
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A field under its name, with what is wrong with it beside the name.
    private func row(_ field: Field, _ name: String, _ control: NSView) -> NSView {
        let label = Chrome.label(name), note = Self.problemLabel()
        note.alignment = .right
        note.setContentHuggingPriority(.init(1), for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setAccessibilityLabel(name)
        let stack = Self.column([Self.line([label, note], .firstBaseline, spacing: 8), control], spacing: 4)
        rows[field] = stack
        notes[field] = note
        return stack
    }

    private func list() -> NSView {
        let column = NSTableColumn(identifier: .init("look"))
        column.width = 250
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.rowHeight = 50
        table.backgroundColor = EditorTheme.background
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.registerForDraggedTypes([PublishTable.row])
        table.setAccessibilityLabel("Looks")
        table.onDelete = { [weak self] in self.map { $0.remove($0.table.selectedRowIndexes) } }
        let menu = NSMenu()
        for (title, action) in [("Make Cover", #selector(makeCover)), ("Move Up", #selector(moveRowUp)),
                                ("Move Down", #selector(moveRowDown)), ("Remove", #selector(removeRows))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.setContentHuggingPriority(.init(1), for: .vertical)

        let note = Chrome.label("", color: EditorTheme.error)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notes[.items] = note
        let bar = Chrome.bar([Chrome.label("Looks", color: EditorTheme.text), note, Chrome.flexible(),
                              Chrome.button("Use Rotation", target: self, action: #selector(useRotation))])
        let pane = Chrome.pane([bar, scroll])
        pane.widthAnchor.constraint(equalToConstant: 270).isActive = true
        return pane
    }

    private func fill() {
        titleField.stringValue = draft.title
        summaryField.stringValue = draft.summary
        slugField.stringValue = draft.slug
        slugField.isEnabled = draft.updating == nil
        license.selectItem(at: PublishDraft.licenses.firstIndex { $0.spdx == draft.license }.map { $0 + 1 } ?? 0)
        gallery.place = "collection"
        // The whole card is the button here: there is no editor behind it to open.
        gallery.onOpen = { [weak self] in self?.toggle($0) }
        gallery.onChange = { [weak self] in self?.picked($0) }
        refresh()
    }

    // MARK: - What the platform knows

    private func connect() async {
        do {
            let handle = try await host.service.handle()
            // Asking for more without one would open an account for somebody
            // who has only opened a sheet.
            let listed = handle == nil ? [] : try await host.service.mySubmissions().map(\.id)
            account = Account(handle: handle, listed: listed)
            if sending == nil { say("") }
        } catch { say(error.localizedDescription, isError: true) }
        refresh()
    }

    private var handle: String { account?.handle ?? handleField.stringValue }

    // MARK: - Showing

    private func say(_ text: String, isError: Bool = false) {
        status.stringValue = text
        status.toolTip = text.isEmpty ? nil : text
        status.textColor = isError ? EditorTheme.error : EditorTheme.dim
    }

    /// As last worked out, for the rows as they are made.
    private var found: [Field: String] = [:]

    private func problems() -> [Field: String] {
        var found = draft.problems(in: shaders, handle: handle, listed: account?.listed ?? [])
        if account == nil { found[.handle] = nil }
        if !draft.hasImage, found[.poster] == nil, let cover, still?.look != cover, !isDrawingStill {
            found[.poster] = "Could not draw the cover"
        }
        return found.merging(answers) { _, answer in answer }
    }

    private func refresh() {
        found = problems()
        for (field, note) in notes { note.stringValue = visited.contains(field) ? found[field] ?? "" : "" }
        // Not something to be filled in, so said at once.
        notes[.poster]?.stringValue = found[.poster] ?? ""
        if draft.kind == .screensaver, let item = draft.items.first { notes[.items]?.stringValue = found[.item(item)] ?? "" }
        if draft.kind == .screensaver { notes[.items]?.isHidden = notes[.items]?.stringValue.isEmpty == true }
        rows[.handle]?.isHidden = account == nil || account?.handle != nil
        rows[.license]?.isHidden = !draft.asksLicense(in: shaders)
        linkPrefix.stringValue = "\(PublishDraft.linkPrefix(draft.kind))\(handle.isEmpty ? "" : handle + "/")"
        coverButton.isHidden = !draft.hasImage
        submitButton.isEnabled = sending == nil
        for case let row as PublishRow in (0..<table.numberOfRows).map({ table.view(atColumn: 0, row: $0, makeIfNecessary: false) }) {
            row.problem = found[.item(row.look)]
        }
    }

    // MARK: - Fields

    func controlTextDidChange(_ note: Notification) {
        guard let control = note.object as? NSTextField else { return }
        switch control {
        case titleField:
            draft.title = control.stringValue
            visited.insert(.title)
            if slugFollowsTitle {
                draft.slug = PublishDraft.slug(from: draft.title)
                slugField.stringValue = draft.slug
                visited.insert(.slug)
            }
        case summaryField:
            draft.summary = control.stringValue
            visited.insert(.summary)
        case slugField:
            draft.slug = control.stringValue
            slugFollowsTitle = false
            visited.insert(.slug)
        case handleField:
            answers[.handle] = nil
            visited.insert(.handle)
        default: return
        }
        refresh()
    }

    @objc private func licenseChosen() {
        let index = license.indexOfSelectedItem - 1
        draft.license = PublishDraft.licenses.indices.contains(index) ? PublishDraft.licenses[index].spdx : nil
        visited.insert(.license)
        refresh()
    }

    // MARK: - Poster

    /// The look whose still is the poster: the first a cover row stands for.
    private var cover: LerpRotationEntry? { draft.items.first.flatMap { shaders.looks(of: $0).first } }
    private var isDrawingStill = false

    private func use(_ image: CGImage) {
        draft.hasImage = true
        poster.show(image, adjustable: true)
        refresh()
    }

    @objc private func useCover() {
        draft.hasImage = false
        showStill()
    }

    @objc private func chooseImage() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            guard let image = PublishPoster.image(CGImageSourceCreateWithURL(url as CFURL, nil)) else {
                self?.say("Not an image", isError: true)
                return
            }
            self?.use(image)
        }
    }

    /// The cover's still, drawn if there is none yet, unless it may not be used.
    private func showStill() {
        guard !draft.hasImage else { return refresh() }
        posterStills.cancel()
        isDrawingStill = false
        guard let cover, let shader = shaders[cover.shader], shaders.stillProblem(of: cover) == nil else {
            poster.show(nil, adjustable: false)
            return refresh()
        }
        if let still, still.look == cover {
            poster.show(still.image, adjustable: false)
            return refresh()
        }
        poster.show(nil, adjustable: false)
        isDrawingStill = true
        posterStills.start([.init(entry: cover, shader: shader)], onImage: { [weak self] look, image in
            guard let self, let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            still = (look, picture)
        }, onProgress: { _, _ in }, onFinished: { [weak self] in
            guard let self else { return }
            isDrawingStill = false
            if let still, still.look == self.cover, !draft.hasImage { poster.show(still.image, adjustable: false) }
            refresh()
        })
        refresh()
    }

    // MARK: - Looks

    /// The gallery and the list are two views of `draft.items`.
    private func itemsChanged() {
        defer { showStill() }
        guard draft.kind == .collection else { return }
        found = problems()
        table.reloadData()
        gallery.show(shaders: shaders.all, selection: PublishDraft.selection(of: draft.items, in: shaders))
        let missing = draft.items.compactMap { shaders.looks(of: $0).first }.filter { pictures[$0] == nil }
        rowStills.start(missing.compactMap { look in shaders[look.shader].map { .init(entry: look, shader: $0) } },
                        onImage: { [weak self] look, image in
            guard let self else { return }
            pictures[look] = image
            for case let row as PublishRow in (0..<table.numberOfRows)
                .map({ self.table.view(atColumn: 0, row: $0, makeIfNecessary: false) })
            where shaders.looks(of: row.look).first == look { row.picture.image = image }
        }, onProgress: { _, _ in }, onFinished: {})
    }

    private func picked(_ selection: LerpRotationSelection) {
        visited.insert(.items)
        draft.items = PublishDraft.rows(Set(selection.playable), keeping: draft.items, in: shaders.looks)
        itemsChanged()
    }

    /// A card: all of its shader, or the one preset the search found it by.
    private func toggle(_ look: LerpRotationEntry) {
        let selection = gallery.selection, preset = gallery.matchedPreset(of: look.shader)
        picked(selection.applying {
            if let preset { $0.setLook(preset, on: !selection.plays(preset)) }
            else { $0.setShader(look.shader, on: !selection.shaderPlays(look.shader)) }
        })
    }

    @objc private func useRotation() {
        visited.insert(.items)
        draft.items = PublishDraft.rows(from: host.rotation(), in: shaders)
        itemsChanged()
    }

    /// The rows a menu command is about: the selected ones, or the one clicked
    /// when it is not among them.
    private var commanded: IndexSet {
        let clicked = table.clickedRow
        return clicked < 0 || table.selectedRowIndexes.contains(clicked) ? table.selectedRowIndexes : [clicked]
    }

    private func move(_ rows: IndexSet, to index: Int) {
        guard !rows.isEmpty else { return }
        let moved = rows.map { draft.items[$0] }, first = index - rows.count(in: 0..<index)
        draft.items = draft.items.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
        draft.items.insert(contentsOf: moved, at: first)
        itemsChanged()
        table.selectRowIndexes(IndexSet(first..<first + rows.count), byExtendingSelection: false)
    }

    @objc private func makeCover(_ sender: Any?) { move(commanded, to: 0) }
    @objc private func moveRowUp(_ sender: Any?) { commanded.first.map { move(commanded, to: max(0, $0 - 1)) } }
    @objc private func moveRowDown(_ sender: Any?) {
        commanded.last.map { move(commanded, to: min(draft.items.count, $0 + 2)) }
    }
    @objc private func removeRows(_ sender: Any?) { remove(commanded) }

    private func remove(_ rows: IndexSet) {
        guard !rows.isEmpty else { return }
        visited.insert(.items)
        draft.items = draft.items.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
        itemsChanged()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { draft.items.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = draft.items[row]
        let view = PublishRow(item, title: shaders.title(of: item), isCover: row == 0)
        view.picture.image = shaders.looks(of: item).first.flatMap { pictures[$0] }
        view.problem = found[.item(item)]
        return view
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: PublishTable.row)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        table.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let rows = (info.draggingPasteboard.pasteboardItems ?? [])
            .compactMap { $0.string(forType: PublishTable.row).flatMap(Int.init) }
        move(IndexSet(rows), to: row)
        return !rows.isEmpty
    }

    // MARK: - Sending

    @objc private func cancel(_ sender: Any?) {
        sending?.cancel()
        guard let window else { return }
        window.sheetParent?.endSheet(window)
    }

    @objc private func submit() {
        guard sending == nil else { return }
        window?.makeFirstResponder(nil)
        visited = [.handle, .title, .summary, .slug, .poster, .license, .items]
        answers = [:]
        say("Sending…")
        sending = Task {
            await send()
            sending = nil
        }
    }

    private func send() async {
        if account == nil { await connect() }
        guard account != nil else { return }
        guard !isDrawingStill else { return say("The cover is still being drawn", isError: true) }
        guard problems().isEmpty else {
            say("")
            if let row = draft.items.firstIndex(where: { found[.item($0)] != nil }) { table.scrollRowToVisible(row) }
            return NSSound.beep()
        }
        // As it was when Submit was pressed. The fields stay live.
        let draft = draft, handle = handle, picture = poster.image, crop = poster.crop
        await compile(draft)
        guard answers.isEmpty else { return say("") }
        do {
            guard let picture, let crop else { throw PublishError("There is no poster") }
            let made = try draft.submission(in: shaders, handle: handle, poster: PublishPoster.jpeg(picture, crop: crop),
                                            listed: account?.listed ?? [])
            try Task.checkCancellation()
            // Last, because it cannot be undone.
            if account?.handle == nil {
                do { account?.handle = try await host.service.claimHandle(handle) } catch {
                    answers[.handle] = error.localizedDescription
                    return say("")
                }
            }
            try Task.checkCancellation()
            let id = try await host.service.submit(made)
            finish(id, keep: { try PublishSent.standard.save(made, as: id) })
        } catch { say(error.localizedDescription, isError: true) }
    }

    /// Nobody can review a file that does not compile. In a library of its own,
    /// so that a failure leaves no error in the app's.
    private func compile(_ draft: PublishDraft) async {
        let trial = ShaderLibrary(device: host.library.device)
        for shader in draft.uploads(in: shaders).map(\.shader) {
            let compiles = await withCheckedContinuation { done in
                trial.pipeline(for: shader, qos: .userInitiated) { result in
                    if case .success = result { done.resume(returning: true) } else { done.resume(returning: false) }
                }
            }
            guard !compiles else { continue }
            for item in draft.items where item.shader == shader.name { answers[.item(item)] = "Does not compile" }
        }
    }

    /// Sent. The list of submissions says what state it is in.
    private func finish(_ id: Community.ListingID, keep: () throws -> Void) {
        var note: String?
        do { try keep() } catch { note = "Sent, but no copy could be kept to edit: \(error.localizedDescription)" }
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window)
        PublishSubmissions.show(on: parent, host: host, note: note)
    }
}

// MARK: - Pieces

extension NSView {
    /// A line between two columns.
    fileprivate static func publishRule() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = InspectorStyle.hairline
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }
}

private final class PublishTable: NSTableView {
    static let row = NSPasteboard.PasteboardType("com.hergenroeder.lerping.publish-row")
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if ["\u{7F}", "\u{F728}"].contains(event.charactersIgnoringModifiers) { onDelete?() }
        else { super.keyDown(with: event) }
    }
}

/// One chosen look: its still, its name, and what is wrong with it.
private final class PublishRow: NSTableCellView {
    let look: LerpRotationEntry
    let picture = NSImageView()
    private let detail = Chrome.label("", size: 10)
    private let isCover: Bool

    var problem: String? {
        didSet {
            detail.stringValue = problem ?? (isCover ? "Cover" : "")
            detail.textColor = problem == nil ? EditorTheme.dim : EditorTheme.error
            detail.isHidden = detail.stringValue.isEmpty
        }
    }

    init(_ look: LerpRotationEntry, title: String, isCover: Bool) {
        self.look = look
        self.isCover = isCover
        super.init(frame: .zero)
        picture.imageScaling = .scaleProportionallyUpOrDown
        let text = NSStackView(views: [Chrome.label(title, size: 12, color: EditorTheme.text), detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let stack = NSStackView(views: [picture, text])
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalToConstant: 29),
            picture.heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}
