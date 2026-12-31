import CoreGraphics
import Foundation
import ImageIO
import Metal

/// Preview stills for the rotation gallery: one per (shader, preset), rendered
/// offscreen through the same `LerpSnapshot` path the screensaver's wallpaper
/// handoff uses, cached on disk, and delivered to the UI as they arrive.
///
/// ## Why this is not just a loop
///
/// A 240×360 still costs ~65 ms, and there are 123 of them. Rendering them
/// serially on the main thread would take ~7 s with the window frozen, which is
/// not a thing a window is allowed to do. So:
///
/// - **Nothing blocks.** `start` returns immediately; tiles fill in as their
///   images land, in whatever order they land.
/// - **Cheapest source first.** Memory, then the read-only stills baked into the
///   host bundle, then the writable cache, then — only for what none of those
///   had — the GPU.
/// - **Then parallel.** The misses are grouped by shader and dealt round-robin
///   to a small pool of workers, each with a `ShaderLibrary` and `LerpRenderer`
///   of its own (neither is thread-safe; a `MTLDevice` is). Grouping by shader
///   matters: pipeline compilation dominates the cost, and one worker taking a
///   whole shader compiles it once for all of its presets.
///
/// ## Why the cache key is what it is
///
/// A frame is a pure function of (shader source, parameters, time, seed, size),
/// so the key is exactly that: the entry, a stable hash of the shader's *source
/// text*, and the recipe. Editing one `.metal` file changes that file's hash and
/// therefore misses only that shader's tiles — every other shader keeps its
/// cached stills. The hash is FNV-1a rather than `String.hashValue`, which is
/// seeded per process and would invalidate the whole cache on every launch.
///
/// That one property is also what makes the bundled tier safe. `make saver`
/// renders the stills into `Contents/Resources/Thumbnails` under exactly these
/// filenames, so a baked still and a freshly rendered one are the same file for
/// the same shader source — and a `.metal` that has been changed without its
/// still being redrawn simply misses, and is drawn at runtime. A stale bundled
/// still cannot be shown, because a stale one has a different name.
///
/// The stills are rendered at a fixed `time` and `seed` so they are the same
/// pictures every time the gallery opens, and so two hosts agree about what a
/// look looks like.
public final class RotationThumbnails {

    /// Everything that goes into a still besides the shader itself. `version`
    /// exists so a change to how stills are made can invalidate the cache
    /// without anyone having to find and delete it.
    /// v2: stills are tagged Display P3, matching the live layer, not sRGB.
    /// v3: no captions; a splat's size is capped in proportion to the frame.
    /// v4: drawn in `LerpRenderMode.still`, so the critter is its fixture and
    ///     not whatever ledger and hour were live when the playground first
    ///     drew it — the still its hover preview could never continue.
    public struct Recipe {
        public var width = 240
        public var height = 360
        /// Far enough in that nothing is still easing out of its t=0 pose.
        public var time: Float = 6
        /// Fixed, so a tile is the same picture on every launch.
        public var seed: Float = 0.37
        public var version = 4

        public init() {}

        /// A collection's poster: the same still, big enough to fill a card
        /// most of a window high.
        public static let poster: Recipe = {
            var recipe = Recipe()
            recipe.width = 640
            recipe.height = 960
            return recipe
        }()

        /// The iOS app's card, twice the gallery's still: sharp at 240 points
        /// wide on a 2x screen.
        public static let card: Recipe = {
            var recipe = Recipe()
            recipe.width = 480
            recipe.height = 720
            return recipe
        }()

        public var token: String { "\(width)x\(height)-t\(time)-s\(seed)-v\(version)" }

        /// Told apart in the file name as well as in the hash, so that clearing
        /// out one size's old stills cannot take another's. The gallery's own
        /// size is the plain name.
        var suffix: String {
            let gallery = Recipe()
            return width == gallery.width && height == gallery.height ? "" : "-\(width)x\(height)"
        }
    }

    /// One thing to draw: the rotation entry and the shader it belongs to.
    public struct Job {
        public let entry: LerpRotationEntry
        public let shader: LerpShader

        public init(entry: LerpRotationEntry, shader: LerpShader) {
            self.entry = entry
            self.shader = shader
        }
    }

    /// Every look these shaders offer, paired with the shader it came from —
    /// the whole work list, in rotation order.
    public static func jobs(for shaders: [LerpShader]) -> [Job] {
        let byName = Dictionary(uniqueKeysWithValues: shaders.map { ($0.name, $0) })
        return shaders.rotationEntries().compactMap { entry in
            byName[entry.shader].map { Job(entry: entry, shader: $0) }
        }
    }

    /// One job a shader: the first look it offers, which is what its card shows
    /// and what opens from it.
    public static func cards(for shaders: [LerpShader]) -> [Job] {
        shaders.compactMap { shader in
            [shader].rotationEntries().first.map { Job(entry: $0, shader: shader) }
        }
    }

    public let recipe: Recipe
    private let searchURLs: [URL]
    private let directory: URL
    /// Directories searched for a ready-made still but never written to: the
    /// stills baked into the host bundle. See `bundledDirectory(in:)`.
    private let readOnlyDirectories: [URL]

    /// Decoded stills, keyed the same way the files are. Held so a filter
    /// change or a window resize redraws instantly.
    private var memory: [String: LerpImage] = [:]

    /// Bumped by every `start` and every `cancel`; a delivery from an older
    /// generation is dropped rather than painted over the new one.
    private var generation = 0

    /// Reported in the host log: how many stills came off disk versus how many
    /// the GPU had to draw. A warm gallery is all hits.
    private(set) public var diskHits = 0
    /// The part of `diskHits` that came out of the host bundle rather than out
    /// of the writable cache — inside the screensaver's sandbox that is the
    /// number that matters, because it is the work the GPU did not have to do.
    private(set) public var bundledHits = 0
    private(set) public var memoryHits = 0
    private(set) public var rendered = 0
    private(set) public var failed: [String] = []
    private let queue = DispatchQueue(label: "lerping.rotation.thumbnails", qos: .userInitiated)
    private let lock = NSLock()

    public init(searchURLs: [URL], recipe: Recipe = Recipe(), directory: URL? = nil,
                readOnlyDirectories: [URL] = []) {
        self.searchURLs = searchURLs
        self.recipe = recipe
        self.directory = directory ?? Self.defaultDirectory
        self.readOnlyDirectories = readOnlyDirectories
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    // MARK: - Where the cache lives

    /// `~/Library/Caches/<bundle id>/RotationThumbnails`: regenerable data,
    /// outside the repo and scoped to its host app.
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let id = Bundle.main.bundleIdentifier ?? "com.hergenroeder.lerping.playground"
        return base.appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("RotationThumbnails", isDirectory: true)
    }

    /// A cache directory a *sandboxed* host can actually write.
    ///
    /// The screensaver's Options… sheet is built inside `legacyScreenSaver`,
    /// which is App Sandboxed. `NSHomeDirectory()` there is the sandbox
    /// container, and the container is the only place it may write — the real
    /// `~/Library` is denied, exactly as it is for the wallpaper handoff (see
    /// `LerpSaverView.writableWallpaperDirectory`). The real home is kept as a
    /// second candidate so an unsandboxed host such as the preview app lands
    /// somewhere sensible instead of nowhere.
    ///
    /// Each candidate is probed by writing a file, because "the sandbox will let
    /// me write here" is not something to assume.
    public static func writableCacheDirectory(named name: String) -> URL? {
        LerpFileLocations.writableHomeDirectory(appending: "Library/Caches/" + name)
    }

    /// Where a host bundle keeps the stills that were rendered into it at build
    /// time. `Bundle(for:)` is the `.saver` bundle when this code is linked into
    /// it; `Bundle.main` covers the plain executables, where the two differ —
    /// the same pair `ShaderLibrary.builtInDirectory` walks, for the same
    /// reason.
    public static func bundledDirectories() -> [URL] {
        LerpBundleResources.directories(named: bundledFolder)
    }

    #if os(macOS)
    /// The installed screensaver's baked stills, for hosts that are not the
    /// saver (the playground): same content-addressed filenames, so a hit is
    /// exactly the still this host would have rendered. Without this tier the
    /// playground re-rendered the whole gallery on a cold cache even though
    /// `make saver` had already baked every still.
    public static func installedSaverDirectories() -> [URL] {
        let saver = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Screen Savers/Lerping@Home.saver/Contents/Resources")
            .appendingPathComponent(bundledFolder, isDirectory: true)
        return FileManager.default.fileExists(atPath: saver.path) ? [saver] : []
    }
    #endif

    /// The folder name `make saver` renders into and `bundledDirectories()`
    /// looks for. One constant, so the Makefile and the lookup cannot drift.
    public static let bundledFolder = "Thumbnails"

    public var cacheDirectory: URL { directory }

    /// Deterministic 64-bit FNV-1a. `String.hashValue` is seeded per process, so
    /// using it here would mean a cold cache on every single launch — and a
    /// bundled still whose name no runtime lookup could ever produce. See
    /// `LerpHash`.
    public static func hash(_ text: String) -> String {
        String(format: "%016llx", LerpHash.fnv1a(text))
    }

    /// Ordered shader identity used to decide whether a gallery needs reloading.
    public static func fingerprint(for shaders: [LerpShader]) -> String {
        shaders.map { $0.name + ":" + hash($0.source) }.joined(separator: ",")
    }

    /// The cache key for a look: what it is, what its shader's source says, and
    /// how the still is made. Any of the three changing is a different picture.
    public func key(entry: LerpRotationEntry, source: String) -> String {
        Self.hash(entry.key + "\u{1}" + source + "\u{1}" + recipe.token)
    }

    /// `voronoi-Molten-4f0c….heic` — the hash is what makes it unique; the
    /// readable part is so the cache directory can be looked at by a human.
    public func fileName(entry: LerpRotationEntry, source: String) -> String {
        stem(entry) + "-" + key(entry: entry, source: source) + "." + Self.fileExtension
    }

    /// The readable part: which look, at which size, whatever its source says.
    private func stem(_ entry: LerpRotationEntry) -> String {
        Self.slug(entry.shader) + "-" + Self.slug(entry.preset ?? "defaults") + recipe.suffix
    }

    /// HEIC at `LerpSnapshot.heicQuality`: 7.9 MB for the 123 bundled stills
    /// against 11.5 MB of PNG, at most 3/255 off per channel. `NSImage` decodes
    /// either, so nothing that reads a still had to change.
    public static let fileExtension = "heic"

    /// Extensions a still of ours may have on disk. PNG is the format before
    /// HEIC; it is listed so `prune` and `evictAll` clear an old cache out
    /// instead of leaving it behind, unclaimed, forever.
    static let ownedExtensions: Set<String> = [fileExtension, "png"]

    /// Where this still is written. Always the writable directory: the bundled
    /// tier is read at `existingURL`, never written.
    public func url(entry: LerpRotationEntry, source: String) -> URL {
        directory.appendingPathComponent(fileName(entry: entry, source: source))
    }

    /// The first tier that already holds this still, or nil. The writable cache
    /// comes first only because a still rendered this session is the one most
    /// likely to be warm in the page cache; the two are the same picture by
    /// construction, since the filename carries the source hash.
    public func existingURL(entry: LerpRotationEntry, source: String) -> URL? {
        let name = fileName(entry: entry, source: source)
        for dir in [directory] + readOnlyDirectories {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// A long name is cut and given a few digits of its hash, because every
    /// shader of a downloaded collection starts with the same words.
    private static func slug(_ text: String) -> String {
        let out = String(text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return out.count <= 28 ? out : out.prefix(28) + "-" + hash(text).prefix(6)
    }

    /// A still, decoded *now*, on whatever queue asked — which is always this
    /// cache's own, never the main thread.
    ///
    /// `NSImage(contentsOf:)` only reads the header; the pixels are decoded the
    /// first time the tile is drawn, on the main thread. That was ~1 ms a tile
    /// for PNG and is ~3 ms for HEIC (0.4 s across the whole gallery on an M5),
    /// so the decode moved here, where it is paid as tiles arrive instead of as
    /// the gallery scrolls. nil for a file that is missing, truncated or not an
    /// image, which the callers already treat as a miss.
    static func decodedImage(at url: URL) -> LerpImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let decoded = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        // …and then drawn once into a plain premultiplied BGRA bitmap, the
        // format the window server composites without converting. What ImageIO
        // hands back for a HEIC is not that, and drew ~1.6x slower than a PNG
        // on *every* redraw, not just the first.
        let width = decoded.width, height = decoded.height
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: decoded.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return .lerp(decoded) }
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage() ?? decoded
        return .lerp(image)
    }

    // MARK: - Lookup

    /// The still for a look if it is already decoded, without touching the disk.
    public func image(entry: LerpRotationEntry, source: String) -> LerpImage? {
        lock.lock(); defer { lock.unlock() }
        return memory[key(entry: entry, source: source)]
    }

    // MARK: - Running

    /// Fills in every job's still, cheapest source first, without blocking.
    ///
    /// `onImage` and `onFinished` are called on the main queue. Calling `start`
    /// again supersedes the run in flight.
    public func start(_ jobs: [Job],
                      onImage: @escaping (LerpRotationEntry, LerpImage) -> Void,
                      onProgress: @escaping (_ done: Int, _ total: Int) -> Void,
                      onFinished: @escaping () -> Void) {
        lock.lock()
        generation += 1
        let run = generation
        resetStatistics()
        // Deliver what is already decoded before anything touches the disk, so
        // a filter change or a reopen paints instantly.
        var pending: [Job] = []
        var warm: [(LerpRotationEntry, LerpImage)] = []
        for job in jobs {
            if let image = memory[key(entry: job.entry, source: job.shader.source)] {
                warm.append((job.entry, image))
            } else {
                pending.append(job)
            }
        }
        memoryHits = warm.count
        lock.unlock()

        let total = jobs.count
        var done = warm.count
        DispatchQueue.main.async {
            guard self.isCurrent(run) else { return }
            warm.forEach { onImage($0.0, $0.1) }
            onProgress(done, total)
            if pending.isEmpty { self.finish(run: run, onFinished: onFinished) }
        }
        guard !pending.isEmpty else { return }

        /// One delivery. Counts, then hands the image to the UI.
        func deliver(_ entry: LerpRotationEntry, _ image: LerpImage) {
            DispatchQueue.main.async {
                guard self.isCurrent(run) else { return }
                done += 1
                onImage(entry, image)
                onProgress(done, total)
            }
        }

        queue.async {
            // Phase 1 — the disk, bundle included. A whole warm gallery lands
            // here, and inside the screensaver's sandbox so does a cold one.
            var misses: [Job] = []
            for job in pending {
                guard self.isCurrent(run) else { return }
                let key = self.key(entry: job.entry, source: job.shader.source)
                guard let url = self.existingURL(entry: job.entry, source: job.shader.source),
                      let image = Self.decodedImage(at: url) else {
                    // A half-written file from an interrupted run reads as a
                    // miss and is drawn again, rather than as a broken tile.
                    try? FileManager.default.removeItem(
                        at: self.url(entry: job.entry, source: job.shader.source))
                    misses.append(job)
                    continue
                }
                self.store(image, forKey: key)
                self.countDiskHit(bundled: !url.path.hasPrefix(self.directory.path))
                deliver(job.entry, image)
            }

            // Phase 2 — the GPU, in parallel, a shader at a time. One whose
            // capture is yet to be downloaded would be kept as a black still.
            self.render(misses.filter { !$0.shader.awaitsPack }, run: run, deliver: deliver)

            self.pruneSuperseded(jobs)
            DispatchQueue.main.async {
                self.finish(run: run, onFinished: onFinished)
            }
        }
    }

    /// Renders whatever is missing and returns when it is done — what
    /// `LerpPreview --thumbnails` uses to bake the stills into the `.saver`
    /// bundle at build time. Same key, same files, same pictures as the runtime
    /// path, because it is the runtime path.
    ///
    /// The directory ends up holding these and `others` — the names another
    /// recipe baked beside them — and nothing else.
    @discardableResult
    public func renderMissing(_ jobs: [Job],
                              keeping others: Set<String> = []) -> (rendered: Int, cached: Int, failed: [String]) {
        lock.lock()
        generation += 1
        let run = generation
        resetStatistics()
        lock.unlock()

        var misses: [Job] = []
        for job in jobs {
            if existingURL(entry: job.entry, source: job.shader.source) != nil {
                countDiskHit(bundled: false)
            } else {
                misses.append(job)
            }
        }
        render(misses, run: run, deliver: { _, _ in })
        let expected = fileNames(for: jobs).union(others)
        prune { !expected.contains($0) }
        return (rendered, diskHits, failed)
    }

    /// The files these jobs' stills are kept in.
    public func fileNames(for jobs: [Job]) -> Set<String> {
        Set(jobs.map { fileName(entry: $0.entry, source: $0.shader.source) })
    }

    /// Drops any run in flight. Deliveries already queued are discarded.
    public func cancel() {
        lock.lock()
        generation += 1
        lock.unlock()
    }

    /// Forgets every still it owns, on disk and in memory, so the next `start`
    /// redraws all of them. What the gallery's Regenerate button does. The
    /// bundled tier is not ours to delete and is left alone — a bundled still is
    /// exactly as correct as a rendered one, so there is nothing to gain.
    public func evictAll() {
        cancel()
        lock.lock()
        memory.removeAll()
        lock.unlock()
        let directory = self.directory
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                      includingPropertiesForKeys: nil)) ?? []
            for url in files where Self.ownedExtensions.contains(url.pathExtension) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Internals

    /// Called while `lock` is held by the two synchronous statistic owners.
    private func resetStatistics() {
        diskHits = 0
        bundledHits = 0
        memoryHits = 0
        rendered = 0
        failed = []
    }

    private func isCurrent(_ run: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return generation == run
    }

    private func store(_ image: LerpImage, forKey key: String) {
        lock.lock(); memory[key] = image; lock.unlock()
    }

    private func countDiskHit(bundled: Bool) {
        lock.lock()
        diskHits += 1
        if bundled { bundledHits += 1 }
        lock.unlock()
    }

    private func countRender() { lock.lock(); rendered += 1; lock.unlock() }

    private func finish(run: Int, onFinished: () -> Void) {
        guard isCurrent(run) else { return }
        onFinished()
    }

    /// Renders the misses across a small pool. Each worker owns its own library
    /// and renderer — a library's data providers keep per-frame scratch buffers
    /// and `LerpRenderer` owns a command queue, so neither is shared — while the
    /// `MTLDevice` and the per-device `LerpPipelineCompiler` underneath them are
    /// shared and thread-safe, so a pipeline is still compiled only once.
    private func render(_ jobs: [Job], run: Int,
                        deliver: (LerpRotationEntry, LerpImage) -> Void) {
        guard !jobs.isEmpty else { return }
        // Grouped by shader, in first-seen order, so a worker that takes a
        // shader compiles its pipeline once and reuses it for every preset.
        var order: [String] = []
        var groups: [String: [Job]] = [:]
        for job in jobs {
            if groups[job.shader.name] == nil { order.append(job.shader.name) }
            groups[job.shader.name, default: []].append(job)
        }
        let workers = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        DispatchQueue.concurrentPerform(iterations: min(workers, order.count)) { slot in
            guard let renderer = LerpRenderer() else { return }
            // `.still`, as `RotationPreviewPlayer`'s view is: the still and the
            // preview that continues it must read exactly the same inputs.
            let library = ShaderLibrary(device: renderer.device, extraSearchURLs: searchURLs,
                                        mode: .still)
            var index = slot
            while index < order.count {
                guard isCurrent(run) else { return }
                for job in groups[order[index]] ?? [] {
                    guard isCurrent(run) else { return }
                    let values = job.shader.parameterValues(for: job.entry)
                    let url = url(entry: job.entry, source: job.shader.source)
                    let result = LerpSnapshot.render(shader: job.shader, library: library,
                                                     renderer: renderer,
                                                     width: recipe.width, height: recipe.height,
                                                     time: recipe.time, seed: recipe.seed,
                                                     params: values, captions: false, to: url)
                    guard result.error == nil, let image = Self.decodedImage(at: url) else {
                        lock.lock()
                        failed.append(job.entry.key + ": " + (result.error ?? "unreadable still"))
                        lock.unlock()
                        continue
                    }
                    store(image, forKey: key(entry: job.entry, source: job.shader.source))
                    countRender()
                    deliver(job.entry, image)
                }
                index += workers
            }
        }
    }

    /// Drops the older stills of exactly the looks just drawn — which is how a
    /// shader that was edited stops paying rent for the version before the edit.
    ///
    /// Nothing else in the directory is judged. The Library, Discover and the
    /// posters each ask for a few of the looks and share one cache, so "nobody
    /// here asked for it" is not a reason to delete a still.
    private func pruneSuperseded(_ jobs: [Job]) {
        let current = fileNames(for: jobs)
        let stems = Set(jobs.map { stem($0.entry) })
        prune { name in
            // `<stem>-<16 hex digits>.<extension>`
            let base = (name as NSString).deletingPathExtension
            return !current.contains(name) && stems.contains(String(base.dropLast(17)))
        }
    }

    /// Only ever in the writable directory; the bundle is not ours.
    private func prune(_ isStale: (String) -> Bool) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: nil)) ?? []
        for url in files where Self.ownedExtensions.contains(url.pathExtension) && isStale(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
