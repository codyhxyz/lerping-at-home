import Foundation
import Metal
import simd

// NVIDIA SimReady objects as `scripts/simready-convert.py` packs them: meshes
// (NAME.simr), their ASTC maps (textures/HASH.ltex) and recorded physics
// (SPILL.simt). `make simready` writes them to build/simready, the saver
// carries them in Resources/SimReady, the released app downloads them
// (`LerpPacks`), and a look that draws them says
//
//     // lerp-requires: simready
//
// so it is simply not there in a build without them.

public enum LerpSimReady {
    public static let requirement = "simready"
    static let bundledFolder = "SimReady"

    /// Where the packed objects are, or nil: the host's bundle, else the
    /// checkout this development host was built from.
    static func directory() -> URL? {
        lock.lock(); defer { lock.unlock() }
        if let found { return found }
        var candidates = LerpBundleResources.directories(named: bundledFolder) + LerpPacks.folders(of: requirement) + sourceDirectories
        if let repo = ShaderLocations.repoShaderDirectory() { candidates.append(packed(beside: repo)) }
        found = candidates.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("marbles.simt").path)
        }
        return found
    }

    public static var isInstalled: Bool { directory() != nil }

    /// The pack they are in arrived or went (`LerpPacks`).
    static func forget() {
        lock.withLock { found = nil }
        SimReadyCast.forget()
    }

    /// Called by `ShaderLibrary` with its source-tree search URLs.
    static func addSourceRoots(_ shaderDirectories: [URL]) {
        lock.lock(); defer { lock.unlock() }
        for url in shaderDirectories.map(packed) where !sourceDirectories.contains(url) {
            sourceDirectories.append(url)
        }
    }

    private static func packed(beside shaders: URL) -> URL {
        shaders.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/simready").standardizedFileURL
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sourceDirectories: [URL] = []
    nonisolated(unsafe) private static var found: URL?

    struct Broken: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    /// The JSON head of a packed file, and where its bytes begin.
    static func open<Head: Decodable>(_ url: URL, magic: String, as: Head.Type) throws -> (Head, Data, Int) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 12, data.prefix(4) == Data(magic.utf8), word(data, 4) == 1 else {
            throw Broken("\(url.lastPathComponent) is not a \(magic) file this version reads")
        }
        let body = 12 + word(data, 8)
        guard body <= data.count else { throw Broken("\(url.lastPathComponent) is cut short") }
        return (try JSONDecoder().decode(Head.self, from: data[12..<body]), data, body)
    }

    static func word(_ data: Data, _ offset: Int) -> Int {
        data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}

/// One object: its geometry on the GPU and what draws it.
final class SimReadyAsset {
    struct Head: Decodable {
        struct Part: Decodable { let name: String; let center: [Float]; let size: [Float] }
        struct Material: Decodable {
            let albedo: [Float]; let roughness: Float; let metallic: Float; let ior: Float; let opacity: Float
            let scale: [Float]
            let albedoMap: String?; let normalMap: String?; let ormMap: String?
        }
        struct Draw: Decodable { let part: Int; let material: Int; let first: Int; let count: Int }
        let name: String; let label: String
        let size: [Float]
        let vertices: Int; let indices: Int; let pieces: Int
        let parts: [Part]; let materials: [Material]; let draws: [Draw]
    }

    static let vertexStride = 28

    let head: Head
    let vertices: MTLBuffer, indices: MTLBuffer, pieces: MTLBuffer
    /// Per material: albedo, normal, ORM. nil where the material has a number.
    let maps: [[MTLTexture?]]
    /// The box's size, in metres; it stands on y = 0 over the origin.
    let size: SIMD3<Float>
    var center: SIMD3<Float> { SIMD3(0, size.y / 2, 0) }
    var radius: Float { simd_length(size) / 2 }

    init(_ name: String, in directory: URL, device: MTLDevice, textures: SimReadyTextures) throws {
        let url = directory.appendingPathComponent(name + ".simr")
        let (head, data, body) = try LerpSimReady.open(url, magic: "SIMR", as: Head.self)
        let v = head.vertices * Self.vertexStride, i = head.indices * 4, p = head.pieces * 16
        guard head.vertices > 0, head.indices > 0, head.pieces > 0, data.count == body + v + i + p,
              head.size.count == 3,
              head.draws.allSatisfy({ $0.first >= 0 && $0.count > 0 && $0.first + $0.count <= head.indices
                  && head.materials.indices.contains($0.material) && head.parts.indices.contains($0.part) })
        else { throw LerpSimReady.Broken("\(name).simr does not add up") }
        func buffer(_ from: Int, _ length: Int) throws -> MTLBuffer {
            let made = data.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress! + from, length: length, options: .storageModeShared)
            }
            guard let made else { throw LerpSimReady.Broken("no memory for \(name)") }
            made.label = "simready.\(name)"
            return made
        }
        self.head = head
        vertices = try buffer(body, v)
        indices = try buffer(body + v, i)
        pieces = try buffer(body + v + i, p)
        size = SIMD3(head.size[0], head.size[1], head.size[2])
        maps = try head.materials.map { m in
            try [m.albedoMap, m.normalMap, m.ormMap].map { try $0.map { try textures.texture($0) } }
        }
    }
}

/// Maps are shared by content: the workshop's steel is one texture.
final class SimReadyTextures: @unchecked Sendable {
    private let directory: URL, device: MTLDevice
    private let lock = NSLock()
    private var made: [String: MTLTexture] = [:]

    init(directory: URL, device: MTLDevice) {
        self.directory = directory.appendingPathComponent("textures")
        self.device = device
    }

    func texture(_ name: String) throws -> MTLTexture {
        if let have = lock.withLock({ made[name] }) { return have }
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".ltex"), options: .mappedIfSafe)
        guard data.count > 24, data.prefix(4) == Data("LTEX".utf8) else { throw LerpSimReady.Broken("\(name) is not a texture") }
        let n = (0..<5).map { LerpSimReady.word(data, 4 + $0 * 4) }
        let (w, h, levels, block, srgb) = (n[0], n[1], n[2], n[3], n[4] != 0)
        let format: MTLPixelFormat
        switch (block, srgb) {
        case (5, false): format = .astc_5x5_ldr
        case (6, false): format = .astc_6x6_ldr
        case (6, true): format = .astc_6x6_srgb
        default: throw LerpSimReady.Broken("\(name) is packed in \(block)x\(block) blocks")
        }
        guard (1...8192).contains(w), (1...8192).contains(h), (1...14).contains(levels) else {
            throw LerpSimReady.Broken("\(name) has no sensible size")
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: levels > 1)
        d.mipmapLevelCount = levels
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw LerpSimReady.Broken("no memory for \(name)") }
        texture.label = "simready.\(name)"
        var offset = 24
        for level in 0..<levels {
            let lw = max(1, w >> level), lh = max(1, h >> level)
            let row = (lw + block - 1) / block * 16, bytes = row * ((lh + block - 1) / block)
            guard offset + bytes <= data.count else { throw LerpSimReady.Broken("\(name) is cut short") }
            data.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: level,
                                withBytes: $0.baseAddress! + offset, bytesPerRow: row)
            }
            offset += bytes
        }
        lock.withLock { made[name] = texture }
        return texture
    }
}

/// Physics as it happened: MuJoCo, with each object's own mass and friction.
final class SimReadySpill {
    struct Head: Decodable {
        let rate: Float; let frames: Int; let count: Int
        let assets: [String]; let bodies: [Int]
        let middle: [Float]; let bound: [Float]
        let pour: Float; let lift: Float; let pile: [Float]
    }
    let head: Head
    private let data: Data, body: Int
    var length: Float { Float(head.frames - 1) / head.rate }

    init(_ name: String, in directory: URL) throws {
        (head, data, body) = try LerpSimReady.open(directory.appendingPathComponent(name + ".simt"),
                                                   magic: "SIMT", as: Head.self)
        guard head.frames > 1, head.count > 0, head.bodies.count == head.count, head.middle.count == 3,
              head.bound.count == 3, head.pile.count == 3, head.bodies.allSatisfy(head.assets.indices.contains),
              data.count == body + head.frames * head.count * 14
        else { throw LerpSimReady.Broken("\(name).simt does not add up") }
    }

    /// Where body `b` is at `time`, or nil while it is out of the picture.
    func pose(_ b: Int, at time: Float) -> (SIMD3<Float>, simd_quatf)? {
        let f = min(max(time * head.rate, 0), Float(head.frames - 1) - 0.001)
        let i = Int(f), k = f - Float(i)
        guard let a = frame(i, b), let c = frame(i + 1, b) else { return nil }
        return (simd_mix(a.0, c.0, SIMD3(repeating: k)), simd_quatf(vector: simd_normalize(simd_mix(a.1, c.1, SIMD4(repeating: k)))))
    }

    private func frame(_ i: Int, _ b: Int) -> (SIMD3<Float>, SIMD4<Float>)? {
        let at = body + (i * head.count + b) * 14
        return data.withUnsafeBytes { raw in
            func u(_ k: Int) -> UInt16 { UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: at + k * 2, as: UInt16.self)) }
            if u(0) == .max { return nil }
            var p = SIMD3<Float>()
            for c in 0..<3 { p[c] = (Float(u(c)) / 65534 - 0.5) * 2 * head.bound[c] + head.middle[c] }
            func q(_ k: Int) -> Float { Float(Int16(bitPattern: u(k))) / 32767 }
            return (p, SIMD4(q(4), q(5), q(6), q(3)))   // MuJoCo keeps w first
        }
    }
}

/// The objects one look draws. The last few casts are kept, so a rotation that
/// comes back to a look finds it, and one that moves on lets the memory go.
final class SimReadyCast {
    let assets: [SimReadyAsset]
    let index: [String: Int]

    private init(_ names: [String], device: MTLDevice) throws {
        guard let directory = LerpSimReady.directory() else {
            throw LerpSimReady.Broken("the SimReady objects are not here (run `make simready`)")
        }
        let textures = SimReadyTextures(directory: directory, device: device)
        let lock = NSLock()
        var made = [SimReadyAsset?](repeating: nil, count: names.count)
        var failure: Error?
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            do {
                let asset = try SimReadyAsset(names[i], in: directory, device: device, textures: textures)
                lock.withLock { made[i] = asset }
            } catch { lock.withLock { failure = error } }
        }
        if let failure { throw failure }
        assets = made.map { $0! }
        index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [(key: String, cast: SimReadyCast?)] = []

    static func forget() { lock.withLock { kept = [] } }

    /// The cast of these names, loading it here if nobody has. nil when it
    /// cannot be read, which is logged once.
    static func of(_ names: [String], device: MTLDevice) -> SimReadyCast? {
        let key = "\(device.registryID)|" + names.joined(separator: "|")
        lock.lock(); defer { lock.unlock() }
        if let at = kept.firstIndex(where: { $0.key == key }) {
            let entry = kept.remove(at: at)
            kept.append(entry)
            return entry.cast
        }
        var cast: SimReadyCast?
        do { cast = try SimReadyCast(names, device: device) } catch { NSLog("Lerping: SimReady: %@", "\(error)") }
        kept.append((key, cast))
        if kept.count > 2 { kept.removeFirst() }
        return cast
    }
}
