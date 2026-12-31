import Foundation
import simd

/// One look's worth of staging.
protocol SimReadyScene {
    func cast(_ m: SimReadyMoment) -> [String]
    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame
}

enum SimReadyScenes {
    static func make(_ name: String) -> SimReadyScene? {
        switch name {
        case "spill": SpillScene()
        case "cube": CubeScene()
        case "engine": EngineScene()
        case "flat-lay": FlatLayScene()
        case "weightless": WeightlessScene()
        default: nil
        }
    }

    /// The sets a look can draw, in the order its `set` parameter counts them.
    static let sets = ["marbles", "bakery", "orchard", "workshop", "studio"]

    /// The names in a set, from the catalogue the converter wrote beside them.
    static func names(in set: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if catalog == nil, let directory = LerpSimReady.directory(),
           let data = try? Data(contentsOf: directory.appendingPathComponent("cast.json")) {
            catalog = try? JSONDecoder().decode([String: [String]].self, from: data)
        }
        return catalog?[set] ?? []
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var catalog: [String: [String]]?
}

private func smooth(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
/// Slow at both ends, for things that weigh something.
private func ease(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * t * (t * (t * 6 - 15) + 10) }
private func turn(_ angle: Float, _ axis: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(simd_quatf(angle: angle, axis: axis)) }
private func move(_ v: SIMD3<Float>) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4(v, 1)
    return m
}
private func around(_ center: SIMD3<Float>, _ r: simd_float4x4) -> simd_float4x4 { move(center) * r * move(-center) }

// MARK: - Spill

/// They pour in, land the way things of their weight land, lie there, and then
/// gravity lets go of them one at a time.
private final class SpillScene: SimReadyScene {
    private static let spills = ["marbles", "bakery", "orchard", "workshop"]
    private var loaded: [String: SimReadySpill] = [:]

    private func spill(_ m: SimReadyMoment) -> SimReadySpill? {
        let name = Self.spills[m.choice("set", of: Self.spills.count)]
        if let have = loaded[name] { return have }
        guard let directory = LerpSimReady.directory() else { return nil }
        do { loaded[name] = try SimReadySpill(name, in: directory) } catch { NSLog("Lerping: SimReady: %@", "\(error)") }
        return loaded[name]
    }

    func cast(_ m: SimReadyMoment) -> [String] { spill(m)?.head.assets ?? [] }

    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame {
        var f = SimReadyFrame()
        guard let spill = spill(m) else { return f }
        // The next pour starts while the last few are still rising out of sight,
        // and a launch opens with some already down.
        let cycle = spill.length - 5
        let t = m.time + spill.head.pour * 0.45
        let n = Int(t / cycle)
        for (turn_, at) in [(n - 1, t - Float(n - 1) * cycle), (n, t - Float(n) * cycle)] where turn_ >= 0 && at < spill.length {
            let yaw = turn(m.random(turn_, 1) < 0.5 ? 0 : .pi, SIMD3(0, 1, 0))
            for b in 0..<spill.head.count {
                guard let (p, q) = spill.pose(b, at: at) else { continue }
                f.instances.append(SimReadyInstance(asset: spill.head.bodies[b], part: nil, model: yaw * move(p) * simd_float4x4(q)))
            }
        }
        let wide = max(spill.head.pile[0], spill.head.pile[2] * 1.5), high = max(spill.head.pile[1], 0.03)
        f.fov = 0.44
        let reach = wide * 0.80 / (tan(f.fov / 2) * 1.6)
        let a = 0.5 * sin(m.time * 2 * .pi / 97 + m.seed * 6.28), tilt: Float = 0.52 + 0.10 * sin(m.time * 2 * .pi / 71)
        f.target = SIMD3(0, high * 0.35, 0)
        f.eye = f.target + SIMD3(sin(a) * cos(tilt), sin(tilt), cos(a) * cos(tilt)) * reach
        f.focus = reach - wide * 0.28
        f.blur = m.number("blur", 14)
        f.light = simd_normalize(SIMD3(sin(a - 1.1) * 0.75, 1, cos(a - 1.1) * 0.75))
        f.shadowCenter = SIMD3(0, wide * 0.5, 0)
        f.shadowRadius = wide * 2.3
        f.occlusion = wide * 0.16
        f.floor = m.color("floor", SIMD3(0.6, 0.6, 0.6))
        f.background = m.color("background", SIMD3(0.6, 0.6, 0.6))
        f.fadeFrom = wide * 1.2
        f.fadeTo = wide * 4.2
        f.rig = m.choice("rig", of: 2)
        f.near = reach * 0.05
        return f
    }
}

// MARK: - Cube

/// Twenty-seven cubelets that scramble themselves and work their way back.
private final class CubeScene: SimReadyScene {
    func cast(_ m: SimReadyMoment) -> [String] { ["toys_rubiksCube_a01"] }

    private static let moves = 21
    private static let quick: Float = 0.24, slow: Float = 0.62, mixed: Float = 1.2, solved: Float = 5
    private static let cycle = Float(moves) * (quick + slow) + mixed + solved

    private struct Move { let axis: Int, layer: Int, quarter: Float }

    /// The scramble for one cube and one cycle: never the same face twice running.
    private func scramble(_ salt: UInt32) -> [Move] {
        var out: [Move] = []
        var last = -1
        for i in 0..<Self.moves {
            var face = Int(SimReadyMoment.random(i, 11, salt: salt) * 6) % 6
            if face == last { face = (face + 1 + Int(SimReadyMoment.random(i, 12, salt: salt) * 5) % 5) % 6 }
            last = face
            let way = SimReadyMoment.random(i, 13, salt: salt)
            out.append(Move(axis: face / 2, layer: face % 2 == 0 ? -1 : 1, quarter: way < 0.42 ? 1 : way < 0.84 ? -1 : 2))
        }
        return out
    }

    /// Every cubelet's turn about the cube's middle, `at` seconds into a cycle.
    private func pose(at: Float, salt: UInt32, homes: [SIMD3<Int>]) -> [simd_quatf] {
        let plan = scramble(salt)
        var turns = [simd_quatf](repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: homes.count)
        func apply(_ move: Move, _ share: Float) {
            var axis = SIMD3<Float>()
            axis[move.axis] = 1
            let q = simd_quatf(angle: move.quarter * share * .pi / 2, axis: axis)
            for i in homes.indices {
                let now = turns[i].act(SIMD3<Float>(homes[i]))
                if Int(now[move.axis].rounded()) == move.layer { turns[i] = simd_normalize(q * turns[i]) }
            }
        }
        let mixing = Float(Self.moves) * Self.quick
        if at < Self.solved { return turns }
        let t = at - Self.solved
        if t < mixing {
            let k = Int(t / Self.quick)
            for i in 0..<k { apply(plan[i], 1) }
            if k < plan.count { apply(plan[k], smooth(t / Self.quick - Float(k))) }
            return turns
        }
        for move in plan { apply(move, 1) }
        let back = t - mixing - Self.mixed
        guard back > 0 else { return turns }
        let k = min(Int(back / Self.slow), plan.count)
        for i in 0..<k { let m = plan[plan.count - 1 - i]; apply(Move(axis: m.axis, layer: m.layer, quarter: -m.quarter), 1) }
        if k < plan.count {
            let m = plan[plan.count - 1 - k]
            // A flick, then a beat before the next.
            apply(Move(axis: m.axis, layer: m.layer, quarter: -m.quarter), ease((back / Self.slow - Float(k)) * 1.25))
        }
        return turns
    }

    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame {
        var f = SimReadyFrame()
        let asset = cast.assets[0], c = asset.center, side = asset.size.x, pitch = side / 3
        let homes = asset.head.parts.map { part in
            SIMD3<Int>((0..<3).map { Int(((part.center[$0] - c[$0]) / pitch).rounded()) })
        }
        let many = max(1, Int(m.number("cubes", 1).rounded()))
        let columns = many == 1 ? 1 : max(1, Int((Float(many) * 1.7).squareRoot().rounded()))
        let rows = (many + columns - 1) / columns
        for i in 0..<many {
            let offset = many == 1 ? 6.0 : m.random(i, 3) * Self.cycle
            let t = m.time + offset, n = Int(t / Self.cycle)
            let turns = pose(at: t - Float(n) * Self.cycle, salt: UInt32(truncatingIfNeeded: i &* 7919 &+ n &* 104_729 &+ Int(m.seed * 60000)), homes: homes)
            var place: simd_float4x4
            if many == 1 {
                place = move(SIMD3(0, side * 0.42 + 0.004 * sin(m.time * 0.9), 0)) * around(c, turn(1.2 + m.time * 0.16, SIMD3(0, 1, 0)))
            } else {
                let x = Float(i % columns) - Float(columns - 1) / 2, z = Float(i / columns) - Float(rows - 1) / 2
                let drift = Float((i / columns) % 2) * 0.5 - 0.25
                place = move(SIMD3((x + drift) * side * 1.9, side * 0.30 + side * 0.08 * sin(m.time * 0.7 + Float(i) * 2.1), z * side * 1.75))
                    * around(c, turn(m.time * 0.1 + m.random(i, 5) * 6.28, SIMD3(0, 1, 0)))
            }
            for (p, q) in turns.enumerated() {
                f.instances.append(SimReadyInstance(asset: 0, part: p, model: place, local: around(c, simd_float4x4(q))))
            }
        }
        let wide = many == 1 ? side : side * 1.75 * Float(max(rows, 2))
        f.fov = 0.42
        let tilt: Float = many == 1 ? 0.46 : 0.82
        let reach = many == 1 ? side * 6.6 : wide * 0.70 / tan(f.fov / 2) / 1.6
        f.target = SIMD3(0, many == 1 ? side * 0.80 : side * 0.6, 0)
        let a: Float = (many == 1 ? 0.6 : 0) + 0.15 * sin(m.time * 0.05)
        f.eye = f.target + SIMD3(sin(a) * cos(tilt), sin(tilt), cos(a) * cos(tilt)) * reach
        f.focus = many == 1 ? reach - side * 0.6 : reach
        // Over the camera's left shoulder.
        f.light = simd_normalize(SIMD3(sin(a - 0.75), 1.15, cos(a - 0.75)))
        f.blur = m.number("blur", 10)
        f.shadowCenter = SIMD3(0, side * 0.6, 0)
        f.shadowRadius = many == 1 ? side * 2.6 : wide * 1.7
        f.occlusion = side * 0.5
        f.floor = m.color("floor", SIMD3(0.6, 0.6, 0.6))
        f.background = m.color("background", SIMD3(0.6, 0.6, 0.6))
        f.fadeFrom = many == 1 ? side * 3 : wide * 1.4
        f.fadeTo = many == 1 ? side * 11 : wide * 4
        f.rig = m.choice("rig", of: 2)
        f.near = reach * 0.05
        return f
    }
}

// MARK: - Engine

/// An engine that comes apart along the lines it went together on.
private final class EngineScene: SimReadyScene {
    private static let engines = ["engineAssembly_v12_engine_a01", "engineAssembly_v8_engine_a01"]
    func cast(_ m: SimReadyMoment) -> [String] { [Self.engines[m.choice("engine", of: Self.engines.count)]] }

    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame {
        var f = SimReadyFrame()
        let asset = cast.assets[0], c = asset.center, R = asset.radius
        // Whole, apart, held, together.
        let period = max(16, m.number("period", 52)), t = (m.time / period + 0.17).truncatingRemainder(dividingBy: 1)
        let apart: Float = t < 0.12 ? 0 : t < 0.42 ? (t - 0.12) / 0.30 : t < 0.62 ? 1 : t < 0.92 ? 1 - (t - 0.62) / 0.30 : 0
        let amount = m.number("apart", 1) * apart
        let block = asset.head.parts.indices.max { a, b in
            asset.head.parts[a].size.reduce(1, *) < asset.head.parts[b].size.reduce(1, *)
        } ?? 0
        for (i, part) in asset.head.parts.enumerated() {
            var it = SimReadyInstance(asset: 0, part: i, model: move(-c))
            it.explode = amount
            // Pulleys run on their thin axis; a small one turns faster.
            let s = SIMD3(part.size[0], part.size[1], part.size[2]), r = max(s.x, s.y, s.z) / 2
            let thin = s.x <= s.y && s.x <= s.z ? 0 : s.y <= s.z ? 1 : 2
            let round = [0, 1, 2].filter { $0 != thin }
            if i != block, abs(s[round[0]] - s[round[1]]) < 0.06 * r, part.name.hasPrefix("gear") {
                var axis = SIMD3<Float>()
                axis[thin] = 1
                it.local = around(SIMD3(part.center[0], part.center[1], part.center[2]),
                                  turn(m.time * 0.22 * m.number("revs", 1) / max(r, 0.02), axis))
            }
            f.instances.append(it)
        }
        f.fov = 0.46
        let a = m.time * 2 * .pi / max(20, m.number("orbit", 80)) + 0.9, tilt: Float = 0.24 + 0.14 * sin(m.time * 2 * .pi / 63)
        let reach = R * (3.2 + 2.9 * ease(amount * 0.95))
        f.target = SIMD3(0, 0, 0)
        f.eye = SIMD3(sin(a) * cos(tilt), sin(tilt), cos(a) * cos(tilt)) * reach
        f.focus = reach - R * 0.5
        f.blur = m.number("blur", 8)
        f.shadowRadius = R * (1.1 + 1.5 * amount)
        f.occlusion = R * 0.16
        f.light = simd_normalize(SIMD3(-0.6, 1, 0.5))
        f.lightColor = SIMD3(2.6, 2.5, 2.35)
        f.floor = nil
        f.background = m.color("background", SIMD3(0.01, 0.01, 0.012))
        f.rig = m.choice("rig", of: 2)
        f.near = reach * 0.03
        return f
    }
}

// MARK: - Flat lay

/// Everything squared up on a sheet of paper, seen from straight above.
private final class FlatLayScene: SimReadyScene {
    private struct Item { let asset: Int; let at: SIMD2<Float>; let lay: simd_float4x4; let half: SIMD2<Float>; let high: Float }
    private struct Sheet { let items: [Item]; let size: SIMD2<Float> }
    private var sheets: [String: Sheet] = [:]
    private static let sets = ["workshop", "bakery", "orchard", "studio"]

    func cast(_ m: SimReadyMoment) -> [String] { SimReadyScenes.names(in: Self.sets[m.choice("set", of: Self.sets.count)]) }

    /// How an object lies: its thinnest way up for tools and pens, as it stands
    /// for food; and its long side up the page.
    private static func lay(_ asset: SimReadyAsset, flat: Bool) -> (simd_float4x4, SIMD3<Float>) {
        var s = asset.size, m = matrix_identity_float4x4, up: Float = 1
        if flat, s.y > min(s.x, s.z) * 1.15 {
            if s.x < s.z {
                m = move(SIMD3(s.y / 2, s.x / 2, 0)) * turn(.pi / 2, SIMD3(0, 0, 1)); s = SIMD3(s.y, s.x, s.z)
                // Its top is to the left now; the turn below puts it up the page.
                up = -1
            } else {
                m = move(SIMD3(0, s.z / 2, s.y / 2)) * turn(-.pi / 2, SIMD3(1, 0, 0)); s = SIMD3(s.x, s.z, s.y)
            }
        }
        if s.x > s.z * 1.1 { m = turn(up * .pi / 2, SIMD3(0, 1, 0)) * m; s = SIMD3(s.z, s.y, s.x) }
        return (m, SIMD3(s.x / 2, s.z / 2, s.y))
    }

    /// Rows of about one height, each spaced out to fill the sheet's width, and
    /// the sheet repeating in both directions.
    private func sheet(_ set: String, cast: SimReadyCast) -> Sheet {
        if let have = sheets[set] { return have }
        let flat = set == "workshop" || set == "studio"
        let once = cast.assets.indices.map { i in (i, Self.lay(cast.assets[i], flat: flat)) }
        let laid = (0..<3).flatMap { _ in once }
        let mean = laid.map { $0.1.1.y }.reduce(0, +) / Float(laid.count)
        let gap = mean * 0.36
        // Tall with tall, and everything once before anything comes twice.
        func rank(_ i: Int) -> Float { laid[i].1.1.y * (1 + 0.5 * SimReadyMoment.random(i, 21)) - Float(i / once.count) * 1000 }
        let order = laid.indices.sorted { rank($0) > rank($1) }
        let area = laid.map { ($0.1.1.x * 2 + gap) * ($0.1.1.y * 2 + gap) }.reduce(0, +)
        let width = (area * 1.7).squareRoot()
        var rows: [[Int]] = [[]], used: Float = 0
        for i in order {
            let w = laid[i].1.1.x * 2 + gap
            if used + w > width, !rows[rows.count - 1].isEmpty { rows.append([]); used = 0 }
            rows[rows.count - 1].append(i); used += w
        }
        // A last row too short to space out goes: everything in it is elsewhere too.
        if used < width * 0.7, rows.count > 1 { rows.removeLast() }
        let shuffled = rows.indices.sorted { SimReadyMoment.random($0, 22) < SimReadyMoment.random($1, 22) }
        var items: [Item] = [], y: Float = 0
        for r in shuffled {
            let row = rows[r].sorted { SimReadyMoment.random($0, 23) < SimReadyMoment.random($1, 23) }
            let high = row.map { laid[$0].1.1.y * 2 }.max() ?? 0
            let space = (width - row.map { laid[$0].1.1.x * 2 }.reduce(0, +)) / Float(row.count)
            var x: Float = SimReadyMoment.random(r, 24) * width
            for i in row {
                let (asset, (m, half)) = laid[i]
                items.append(Item(asset: asset, at: SIMD2(x + space / 2 + half.x, y + high / 2), lay: m,
                                  half: SIMD2(half.x, half.y), high: half.z))
                x += half.x * 2 + space
            }
            y += high + gap
        }
        let made = Sheet(items: items, size: SIMD2(width, y))
        sheets[set] = made
        return made
    }

    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame {
        var f = SimReadyFrame()
        let set = Self.sets[m.choice("set", of: Self.sets.count)], sheet = sheet(set, cast: cast)
        let typical = sheet.items.map { max($0.half.x, $0.half.y) }.reduce(0, +) / Float(sheet.items.count)
        let high = typical * 2 * m.number("across", 5.4)
        f.fov = 0.30
        let reach = high / 2 / tan(f.fov / 2)
        let drift = SIMD2<Float>(0.021, 0.0125) * high * m.time + SIMD2(m.seed, m.seed * 3.7) * sheet.size
        // The corner of the sheet the camera is over; far from zero, floats run out.
        let over = SIMD2(drift.x.truncatingRemainder(dividingBy: sheet.size.x), drift.y.truncatingRemainder(dividingBy: sheet.size.y))
        let see = SIMD2(high / 2 * max(1.25, m.aspect), high / 2 * max(1, 1.25 / m.aspect)) * 1.04
        for (i, item) in sheet.items.enumerated() {
            for gx in -2...3 {
                for gy in -2...3 {
                    let p = item.at + SIMD2(Float(gx), Float(gy)) * sheet.size - over
                    let edge = max(item.half.x, item.half.y) + high * 0.12
                    if abs(p.x) > see.x + edge || abs(p.y) > see.y + edge { continue }
                    // Now and then one lifts, turns once, and is put back.
                    let key = i &* 64 &+ gx &* 8 &+ gy, every = 22 + 16 * m.random(key, 31)
                    let beat = (m.time / every + m.random(key, 32)), k = beat - beat.rounded(.down)
                    let s = k * every / 3.4
                    let turning = m.number("turns", 1) > 0 && s < 1
                    let angle = turning ? ease(s) * 2 * .pi : 0
                    // A long thing rolls where it lies; a round one spins.
                    let long = item.half.y > item.half.x * 1.3
                    let body = SIMD3<Float>(0, item.high / 2, 0)
                    let lift = turning ? sin(.pi * s) * (long ? item.half.x + typical * 0.1 : typical * 0.4) : 0
                    let act = around(body, turn(angle, long ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)))
                    f.instances.append(SimReadyInstance(asset: item.asset, part: nil,
                        model: move(SIMD3(p.x, lift, p.y)) * act * item.lay))
                }
            }
        }
        f.target = .zero
        f.eye = SIMD3(0, reach, 0)
        f.up = SIMD3(0, 0, -1)
        f.focus = reach - typical * 0.3
        f.blur = 0
        f.light = simd_normalize(SIMD3(-0.75, 1, -0.55))
        f.lightWidth = 0.09
        f.shadowRadius = simd_length(see) * 1.15
        f.occlusion = typical * 0.55
        f.floor = m.color("floor", SIMD3(0.5, 0.5, 0.5))
        f.floorRoughness = 0.8
        f.background = f.floor!
        f.fadeFrom = simd_length(see) * 3
        f.fadeTo = simd_length(see) * 4
        f.rig = m.choice("rig", of: 2)
        f.near = reach * 0.05
        return f
    }
}

// MARK: - Weightless

/// The same objects with nothing holding them down.
private final class WeightlessScene: SimReadyScene {
    private static let sets = ["bakery", "orchard", "workshop", "studio", "marbles"]
    func cast(_ m: SimReadyMoment) -> [String] { SimReadyScenes.names(in: Self.sets[m.choice("set", of: Self.sets.count)]) }

    func frame(_ m: SimReadyMoment, cast: SimReadyCast) -> SimReadyFrame {
        var f = SimReadyFrame()
        let middling = cast.assets.map(\.radius).sorted()[cast.assets.count / 2]
        // One turbocharger would set the spacing for all the spanners.
        let chosen = cast.assets.indices.filter { cast.assets[$0].radius < middling * 1.6 && cast.assets[$0].radius > middling * 0.5 }
        let sizes = chosen.map { cast.assets[$0].radius }
        let typical = sizes.reduce(0, +) / Float(sizes.count), biggest = sizes.max() ?? typical
        // One to a cell, and never far enough from its middle to meet a neighbour.
        let cell = max(typical * 2.7, biggest * 2.02) / max(0.4, m.number("crowd", 1))
        f.fov = 0.62
        let layers = 6, columns = 11, rows = 7
        let nearest = cell * 1.5
        let flow = m.time * cell * 0.055
        for z in 0..<layers {
            for x in 0..<columns {
                for y in 0..<rows {
                    let i = (z * columns + x) * rows + y
                    // The field slides past, and what leaves one side is next in at the other.
                    let across = Float(columns) * cell
                    var px = (Float(x) + 0.5 * Float(y % 2)) * cell + flow * (1 + 0.15 * Float(z % 2))
                    px = px.truncatingRemainder(dividingBy: across) - across / 2
                    let pick = Int(m.random(i, 60) * Float(chosen.count)) % chosen.count
                    let slack = max(0, cell / 2 - sizes[pick]) * 0.6
                    let bob = SIMD3<Float>((0..<3).map { sin(m.time * (0.10 + 0.08 * m.random(i, 40 + $0)) + m.random(i, 43 + $0) * 6.28) }) * slack
                    let p = SIMD3(px, (Float(y) - Float(rows - 1) / 2 + 0.5 * Float(z % 2)) * cell, -nearest - Float(z) * cell) + bob
                    // Out of the lens's sight by more than its own size.
                    let reach = -p.z * tan(f.fov / 2) + cell
                    if abs(p.y) > reach || abs(p.x) > reach * max(1.25, m.aspect) { continue }
                    let axis = simd_normalize(SIMD3(m.random(i, 50) - 0.5, m.random(i, 51) - 0.5, m.random(i, 52) - 0.5) + SIMD3(0.01, 0.02, 0.0))
                    let q = turn(m.random(i, 53) * 6.28 + m.time * (0.10 + 0.22 * m.random(i, 54)), axis)
                    let asset = chosen[pick]
                    f.instances.append(SimReadyInstance(asset: asset, part: nil, model: move(p) * q * move(-cast.assets[asset].center), layer: min(z, 3)))
                }
            }
        }
        // `slack` keeps each to its own cell, so no sheet reaches into the next.
        // The far ones are all as soft as each other, and share one.
        f.layers = 4
        let deep = nearest + Float(layers) * cell
        f.eye = SIMD3(cell * 0.25 * sin(m.time * 0.07), cell * 0.18 * sin(m.time * 0.053), 0)
        f.target = SIMD3(0, 0, -(nearest + cell * 1.4))
        f.focus = nearest + cell
        f.blur = m.number("blur", 28)
        f.light = simd_normalize(SIMD3(-0.5, 0.9, 0.7))
        f.shadowCenter = SIMD3(0, 0, -deep * 0.5)
        f.shadowRadius = deep * 0.95
        f.occlusion = typical * 0.6
        f.floor = nil
        f.background = m.color("background", SIMD3(0.02, 0.03, 0.05))
        f.rig = m.choice("rig", of: 2)
        f.near = nearest * 0.05
        return f
    }
}
