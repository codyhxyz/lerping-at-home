import AppKit
import AVFoundation

/// What is in a collection, one screensaver at a time and playing: live where
/// it can be, from a clip in the app where it has yet to be downloaded, and the
/// poster of one that is somebody else's.
final class Showcase: NSView {
    private struct Slide {
        let title: String
        /// Nil for the poster.
        let job: RotationThumbnails.Job?
    }

    var onChange: (() -> Void)?

    private let model: DiscoverModel
    private let stage = NSView()
    private let still = ShowcaseStill()
    private let clip = AVPlayerLayer()
    private let clipView = NSView()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private lazy var live = makeLive()
    private let caption = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let film = Filmstrip()
    private let filmScroll = NSScrollView()
    private lazy var arrows = [arrow("chevron.left", "Previous", #selector(previous)), arrow("chevron.right", "Next", #selector(following))]
    private lazy var filmHeight = filmScroll.heightAnchor.constraint(equalToConstant: Filmstrip.height)

    private let stills = RotationThumbnails.playground()
    private var pictures: [LerpRotationEntry: NSImage] = [:]
    private var item: DiscoverItem?
    private var slides: [Slide] = []
    private var at = 0
    private var ready: NSKeyValueObservation?

    static let clips = LerpBundleResources.directories(named: "Showcase").first

    init(_ model: DiscoverModel) {
        self.model = model
        super.init(frame: .zero)
        stage.wantsLayer = true
        stage.layer?.cornerRadius = 14
        stage.layer?.cornerCurve = .continuous
        stage.layer?.masksToBounds = true
        stage.fill(with: still)
        clip.videoGravity = .resizeAspectFill
        clipView.layer = clip       // before `wantsLayer`, so that it is the view's own
        clipView.wantsLayer = true
        stage.fill(with: clipView)

        caption.font = .systemFont(ofSize: 13, weight: .medium)
        caption.lineBreakMode = .byTruncatingTail
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        let words = NSStackView(views: [caption, Chrome.flexible(), count])

        film.onChoose = { [weak self] in self?.go(to: $0) }
        filmScroll.documentView = film
        filmScroll.drawsBackground = false
        filmScroll.hasHorizontalScroller = false
        filmScroll.verticalScrollElasticity = .none

        for view in [stage, words, filmScroll] + arrows {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [stage, words, filmScroll] {
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor)])
        }
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: topAnchor),
            words.topAnchor.constraint(equalTo: stage.bottomAnchor, constant: 10),
            filmScroll.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 10),
            filmScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            filmHeight,
            arrows[0].leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 14),
            arrows[1].trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -14),
            arrows[0].centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            arrows[1].centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        NotificationCenter.default.addObserver(self, selector: #selector(modelChanged), name: DiscoverModel.changed, object: model)
    }

    required init?(coder: NSCoder) { nil }

    private func arrow(_ symbol: String, _ name: String, _ action: Selector) -> NSButton {
        let button = ShowcaseArrow()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        button.target = self
        button.action = action
        button.toolTip = name
        button.refusesFirstResponder = true
        return button
    }

    // MARK: Going through it

    func show(_ item: DiscoverItem) {
        self.item = item
        let catalog = model.catalog
        var found = item.collection.items.compactMap { thing -> Slide? in
            guard let shader = catalog.shaders.named(thing.look.shader), let look = thing.looks(of: shader).first else { return nil }
            return Slide(title: thing.title, job: .init(entry: look, shader: shader))
        }
        // The one the collection is known by comes first.
        if let cover = found.firstIndex(where: { $0.job?.entry.shader == item.collection.cover.shader }) { found.insert(found.remove(at: cover), at: 0) }
        if item.listing?.poster != nil || found.isEmpty {
            found.insert(Slide(title: item.collection.items.map(\.title).formatted(), job: nil), at: 0)
        }
        slides = found
        at = 0
        let many = slides.count > 1
        arrows.forEach { $0.isHidden = !many }
        filmScroll.isHidden = !many
        filmHeight.constant = many ? Filmstrip.height : 0
        film.frame.size = film.size(for: slides.count)
        film.pictures = slides.map { $0.job.flatMap { pictures[$0.entry] } }
        if slides[0].job == nil {
            model.posters.find(for: item, in: catalog) { [weak self] poster in
                guard let self, self.item?.id == item.id, case .image(let image) = poster else { return }
                film.pictures[0] = image
                if at == 0 { still.image = image }
            }
        }
        stills.start(slides.compactMap(\.job), onImage: { [weak self] entry, image in
            guard let self else { return }
            pictures[entry] = image
            guard let index = slides.firstIndex(where: { $0.job?.entry == entry }) else { return }
            film.pictures[index] = image
            if index == at { still.image = image }
        }, onProgress: { _, _ in }, onFinished: {})
        play()
    }

    func step(_ direction: Int) {
        guard slides.count > 1 else { return }
        go(to: (at + direction + slides.count) % slides.count)
    }

    private func go(to index: Int) {
        guard index != at, slides.indices.contains(index) else { return }
        at = index
        play()
    }

    @objc private func previous() { step(-1) }
    @objc private func following() { step(1) }

    override func scrollWheel(with event: NSEvent) {
        // A swipe is one step, however long it is.
        guard event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.phase != .changed else { return }
        switch event.phase {
        case .began: swiped = 0
        case .changed where !swiped.isNaN:
            swiped += event.scrollingDeltaX
            if abs(swiped) > 40 { step(swiped < 0 ? 1 : -1); swiped = .nan }
        default: break
        }
    }
    private var swiped: CGFloat = 0

    // MARK: Playing

    private func play() {
        let slide = slides[at]
        caption.stringValue = slide.title
        count.stringValue = slides.count > 1 ? "\(at + 1) of \(slides.count)" : ""
        setAccessibilityLabel(slide.title)
        film.selected = at
        film.scrollToVisible(film.cell(at).insetBy(dx: -Filmstrip.side, dy: 0))
        still.image = slide.job.flatMap { pictures[$0.entry] } ?? (slide.job == nil ? film.pictures[at] : nil)

        guard let job = slide.job else { return cover() }
        if job.shader.awaitsPack {
            cover()
            if let file = Self.clips?.appendingPathComponent(job.shader.name + ".mp4") { roll(file) }
        } else if let live {
            stopClip()
            // The first one is compiled where it is asked for: after the still is
            // up. Started with nothing to play it would pick something itself.
            DispatchQueue.main.async { [weak self] in
                guard let self, isPlayingLive(job.entry) else { return }
                live.play(job.entry, from: [job.shader])
                live.start()
            }
        }
        onChange?()
    }

    /// Whether this is what is on show, and still here to be drawn.
    private func isPlayingLive(_ entry: LerpRotationEntry) -> Bool {
        guard slides.indices.contains(at), let job = slides[at].job else { return false }
        return job.entry == entry && !job.shader.awaitsPack
    }

    /// The still alone.
    private func cover() {
        stopClip()
        live?.alphaValue = 0
        live?.stop()
    }

    private func roll(_ file: URL) {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        clip.player = player
        self.player = player
        ready = clip.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.reveal(self?.clipView, while: self?.player === player) }
        }
        player.play()
    }

    private func stopClip() {
        ready = nil
        player?.pause()
        looper = nil
        player = nil
        clip.player = nil
        clipView.alphaValue = 0
    }

    private func reveal(_ view: NSView?, while wanted: Bool) {
        guard wanted, let view, view.alphaValue == 0 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; view.animator().alphaValue = 1 }
    }

    func stop() {
        stills.cancel()
        cover()
    }

    /// Its pack arrived or went, so it can be live now, or no longer.
    @objc private func modelChanged() {
        guard window?.isVisible == true, let item, slides.indices.contains(at), let shader = slides[at].job?.shader,
              shader.awaitsPack == (player == nil) else { return }
        let was = slides[at].job?.entry
        show(model.local(item.id) ?? item)
        if let index = slides.firstIndex(where: { $0.job?.entry == was }) { go(to: index) }
    }

    private static let config = LerpMetalView.Config(shaderName: nil, renderScale: 1, shuffleInterval: .infinity)

    private func makeLive() -> LerpMetalView? {
        // As stills are: a caption is for the screensaver, and so is the critter's own life.
        guard let view = LerpMetalView(frame: stage.bounds, mode: .still) else { return nil }
        view.config = Self.config
        view.onCompileError = { _, _ in }   // its still stays up
        view.onLook = { [weak self, weak view] entry in
            guard let self else { return }
            reveal(view, while: isPlayingLive(entry))
        }
        view.alphaValue = 0
        stage.fill(with: view)
        return view
    }
}

private final class ShowcaseStill: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        RotationTile.pictureBacking.setFill()
        bounds.fill()
        guard let image else { return }
        image.draw(in: bounds, from: CollectionPosterView.crop(image.size, filling: bounds.size), operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    }
}

/// A round button that reads on any picture.
private final class ShowcaseArrow: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .white
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        layer?.cornerRadius = 18
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 36), heightAnchor.constraint(equalToConstant: 36)])
    }

    required init?(coder: NSCoder) { nil }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var isHighlighted: Bool { didSet { layer?.backgroundColor = NSColor.black.withAlphaComponent(isHighlighted ? 0.75 : 0.45).cgColor } }
}

/// Everything in the collection, small, with the one on show marked.
private final class Filmstrip: NSView {
    static let side: CGFloat = 48, gap: CGFloat = 8, height: CGFloat = 54

    var pictures: [NSImage?] = [] { didSet { needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var onChoose: ((Int) -> Void)?

    override var isFlipped: Bool { true }

    func size(for count: Int) -> NSSize { NSSize(width: CGFloat(count) * (Self.side + Self.gap) - Self.gap + 6, height: Self.height) }
    func cell(_ index: Int) -> NSRect { NSRect(x: 3 + CGFloat(index) * (Self.side + Self.gap), y: 3, width: Self.side, height: Self.side) }

    override func draw(_ dirtyRect: NSRect) {
        for (index, picture) in pictures.enumerated() where cell(index).insetBy(dx: -3, dy: -3).intersects(dirtyRect) {
            let frame = cell(index), path = NSBezierPath(roundedRect: frame, xRadius: 7, yRadius: 7)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            RotationTile.pictureBacking.setFill()
            frame.fill()
            picture?.draw(in: frame, from: CollectionPosterView.crop(picture!.size, filling: frame.size), operation: .sourceOver,
                          fraction: index == selected ? 1 : 0.7, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
            guard index == selected else { continue }
            let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -2, dy: -2), xRadius: 9, yRadius: 9)
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = pictures.indices.first(where: { cell($0).insetBy(dx: -Self.gap / 2, dy: -4).contains(point) }) { onChoose?(index) }
    }

    override func isAccessibilityElement() -> Bool { false }
}
