import CoreGraphics
import Foundation
import ImageIO

/// `LerpPreview --publish-selftest`: what a listing sends, and everything it
/// must not. CPU only, and nothing leaves this Mac.
///
/// The refusals are docs/collections.md's and the Worker's, written out here
/// again rather than read from the code under test.
enum PublishSelfTest {

    private typealias Check = (Bool, @autoclosure () -> String) -> Void
    private typealias Field = PublishDraft.Field

    static func run() {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: @autoclosure () -> String) {
            if !ok { failures.append(what()) }
        }
        func test(_ name: String, _ body: (Check) throws -> Void) {
            do { try body { ok, what in check(ok, name + ": " + what()) } }
            catch { check(false, "\(name): unexpected error: \(error)") }
        }

        test("rows", rows)
        test("items", items)
        test("text", text)
        test("limits", limits)
        test("source", source)
        test("license", license)
        test("screensaver", screensaver)
        test("poster rule", posterRule)
        test("crop", crop)
        test("poster bytes", posterBytes)
        test("metadata", metadata)
        test("submission", submission)
        test("updating", updating)

        guard failures.isEmpty else {
            for failure in failures { FileHandle.standardError.write(Data(("FAIL  " + failure + "\n").utf8)) }
            PreviewMain.fail("publish self-test: \(failures.count) check\(failures.count == 1 ? "" : "s") failed")
        }
        print("OK    publish: looks collapse and keep their order, items and hashes, every limit at the byte, "
              + "refused source spellings, licenses, one shader to a screensaver, no Minecraft or photo stills, "
              + "2:3 posters without metadata, submission JSON, prefilled updates")
    }

    // MARK: - A Mac

    private static func metal(_ presets: [String] = [], _ lines: String...) -> String {
        (lines + ["// lerp-param: level float 0 10 = 0"]
            + presets.enumerated().map { "// lerp-preset: \"\($1)\" level=\($0 + 1)" }).joined(separator: "\n") + "\n"
    }

    private static let gate = metal([], "// lerp-requires: minecraft")
    private static let water = metal(["Calm", "Deep", "Storm"])
    private static let sign = metal(["Pink", "Green"])

    private static let shipped = [
        LerpShader(name: "water", source: water, isBuiltIn: true, url: nil),
        LerpShader(name: "hill", source: metal(), isBuiltIn: true, url: nil),
        LerpShader(name: "gate", source: gate, isBuiltIn: true, url: nil),
        LerpShader(name: "window", source: metal([], "// lerp-data: image:room"), isBuiltIn: true, url: nil),
        LerpShader(name: "statue", source: metal([], "// lerp-data: splat:statue"), isBuiltIn: true, url: nil),
    ]

    private static func mine(_ name: String, _ source: String) -> LerpShader {
        LerpShader(name: name, source: source, isBuiltIn: false, url: nil)
    }

    private static func shaders(_ own: LerpShader...) -> PublishShaders {
        PublishShaders((shipped + own).sorted { $0.name < $1.name }, shipped: shipped)
    }

    private static func look(_ key: String) -> LerpRotationEntry { LerpRotationEntry(key: key) }
    private static func looks(_ keys: String...) -> [LerpRotationEntry] { keys.map(look) }
    private static func keys(_ rows: [LerpRotationEntry]) -> String { rows.map(\.key).joined(separator: " ") }

    /// One the platform would take, to be spoiled a field at a time.
    private static func draft(_ rows: [LerpRotationEntry], _ kind: Community.Kind = .collection) -> PublishDraft {
        var draft = PublishDraft(kind)
        draft.title = "Neon Nights"
        draft.slug = "neon-nights"
        draft.items = rows
        return draft
    }

    private static func problems(_ draft: PublishDraft, _ shaders: PublishShaders) -> [Field: String] {
        draft.problems(in: shaders, handle: "ada")
    }

    // MARK: - Looks

    private static func rows(_ check: Check) throws {
        let mac = shaders()
        let all = Set(mac.looks.filter { $0.shader == "water" })
        check(all.count == 4, "the fixture has four looks of water, not \(all.count)")
        func rows(_ on: Set<LerpRotationEntry>, _ before: [LerpRotationEntry]) -> String {
            keys(PublishDraft.rows(on, keeping: before, in: mac.looks))
        }

        check(rows(all, []) == "water/*", "every look is one item: \(rows(all, []))")
        check(rows(Set(looks("water/Deep", "water/Calm")), []) == "water/Calm water/Deep", "a few looks are one each")
        check(rows(Set(looks("hill")), []) == "hill/*", "a shader with one look is a whole one: \(rows(Set(looks("hill")), []))")

        let before = looks("water/Storm", "hill/*", "water/Calm")
        let on = Set(looks("water/Storm", "hill", "water/Calm"))
        check(rows(on, before) == keys(before), "an unchanged choice keeps its order: \(rows(on, before))")
        check(rows(on.union(looks("water/Deep")), before) == "water/Storm hill/* water/Calm water/Deep", "a new look goes last")
        check(rows(on.union(all), before) == "water/* hill/*", "a completed shader takes its first look's place")
        check(rows(on.subtracting(looks("hill")), before) == "water/Storm water/Calm", "a look taken out leaves the rest")
        check(rows(Set(looks("hill", "water/Calm", "water/Deep")), looks("water/*", "hill/*"))
              == "water/Calm water/Deep hill/*", "a shader that loses looks keeps its place")
        check(rows([], looks("gone/*", "water/Old", "hill/*")) == "gone/* water/Old",
              "what is not on this Mac stays until it is taken out: \(rows([], looks("gone/*", "water/Old", "hill/*")))")

        let from = PublishDraft.rows(from: looks("hill", "water/Deep", "gone/Red"), in: mac)
        check(keys(from) == "hill/* water/Deep gone/Red", "a rotation comes in in its order: \(keys(from))")

        let selection = PublishDraft.selection(of: looks("water/Deep", "hill/*"), in: mac)
        check(Set(selection.playable) == Set(looks("water/Deep", "hill")), "the picker shows exactly the rows")
        let round = PublishDraft.rows(Set(selection.playable), keeping: looks("water/Deep", "hill/*"), in: mac.looks)
        check(keys(round) == "water/Deep hill/*", "and gives them back unchanged")
    }

    private static func items(_ check: Check) throws {
        // SHA-256 of "abc", from FIPS 180-2.
        check(PortableReference.digest(Data("abc".utf8))
              == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "the digest is SHA-256 in hex")

        let mac = shaders(mine("My Sign", sign), mine("water-copy", water))
        func item(_ key: String) -> Community.Item? { mac.item(for: look(key)) }
        check(item("water/*") == .init(title: "Water", shader: "water", preset: "*", source: nil), "a whole built-in")
        check(item("water") == .init(title: "Water", shader: "water", preset: nil, source: nil), "a built-in's defaults")
        check(item("water/Deep") == .init(title: "Water · Deep", shader: "water", preset: "Deep", source: nil), "a preset")
        check(item("statue/*") == .init(title: item("statue/*")?.title ?? "", shader: "statue", preset: "*", source: nil),
              "a built-in capture is named like any other")
        check(item("My Sign/Pink")?.shader == "my-sign", "a personal shader's name becomes an id")
        check(item("My Sign/Pink")?.source == PortableReference.digest(Data(sign.utf8)), "and it carries its file's hash")
        check(item("water-copy/*") == .init(title: "Water Copy", shader: "water", preset: "*", source: nil),
              "an unchanged copy of a built-in is that built-in: \(String(describing: item("water-copy/*")))")
        check(mac.file(of: "water-copy") == nil && mac.file(of: "water") == nil, "and its file is not uploaded")
        check(problems(draft(looks("water/*", "gate/*", "window/*", "statue/*")), mac).isEmpty,
              "built-in Minecraft, photo and capture looks are fine as items")
    }

    // MARK: - Limits

    private static func text(_ check: Check) throws {
        for (title, slug) in [("Neon Nights!", "neon-nights"), ("  Déjà  Vu ", "deja-vu"), ("A.B_c", "a-b-c"),
                              ("夜", ""), (String(repeating: "a", count: 39) + " b", String(repeating: "a", count: 39))] {
            check(PublishDraft.slug(from: title) == slug, "\(title) makes \(PublishDraft.slug(from: title))")
        }
        let mac = shaders()
        func title(_ title: String) -> String? {
            var draft = draft(looks("hill/*"))
            draft.title = title
            return problems(draft, mac)[.title]
        }
        check(title("") != nil && title("   ") != nil, "a title is needed")
        check(title("Night\u{202E}s") != nil && title("Night\u{200F}s") != nil, "text direction marks are refused")
        check(title("Night\u{7}s") != nil, "control characters are refused")
        check(title("Two\nlines") == nil, "a pasted line break is a space")
        check(title("Ночь 夜 🌃") == nil, "any script will do")

        for handle in ["", "a", "Ada", "ada_l", "-ada", String(repeating: "a", count: 41)] {
            check(draft(looks("hill/*")).problems(in: mac, handle: handle)[.handle] != nil, "\(handle) is not a handle")
        }
        check(draft(looks("hill/*")).problems(in: mac, handle: "lerping")[.handle] == "Taken", "lerping is the app's")

        var other = draft(looks("hill/*"))
        let id = Community.ListingID(.collection, LerpCollectionID("ada/neon-nights")!)
        check(other.problems(in: mac, handle: "ada", listed: [id])[.slug] != nil, "a new listing cannot replace another")
        check(other.problems(in: mac, handle: "ada", listed: [.init(.screensaver, id.path)])[.slug] == nil,
              "but may share a screensaver's link")
        other.updating = id
        check(other.problems(in: mac, handle: "ada", listed: [id])[.slug] == nil, "an update keeps its own")
        for bad in ["", "a", "Neon", "neon nights", "neon-"] {
            other.slug = bad
            check(problems(other, mac)[.slug] != nil, "\(bad) is not a link")
        }
    }

    private static func limits(_ check: Check) throws {
        let mac = shaders()
        // Two bytes each, so a limit in characters would pass twice as many.
        func e(_ bytes: Int) -> String { String(repeating: "é", count: bytes / 2) + String(repeating: "e", count: bytes % 2) }
        var text = draft(looks("hill/*"))
        for (bytes, ok) in [(80, true), (81, false)] {
            text.title = e(bytes)
            check((problems(text, mac)[.title] == nil) == ok, "a title of \(bytes) bytes")
        }
        text.title = "Neon"
        for (bytes, ok) in [(0, true), (160, true), (161, false)] {
            text.summary = e(bytes)
            check((problems(text, mac)[.summary] == nil) == ok, "a summary of \(bytes) bytes")
        }

        let many = PublishShaders([LerpShader(name: "many", source: metal((1...101).map { "P\($0)" }), isBuiltIn: true, url: nil)])
        let all = many.looks.filter { $0.preset != nil }
        check(problems(draft(Array(all.prefix(100))), many)[.items] == nil, "100 items")
        check(problems(draft(Array(all.prefix(101))), many)[.items] != nil, "101 items")
        check(problems(draft([]), many)[.items] != nil, "no items")

        for (bytes, ok) in [(512 * 1024, true), (512 * 1024 + 1, false)] {
            check((PublishSource.problem(in: Data(repeating: 0x20, count: bytes)) == nil) == ok, "a file of \(bytes) bytes")
        }
        let large = (0..<12).map { mine("large-\($0)", metal([], "// \($0)", String(repeating: "x", count: 500_000))) }
        let heavy = PublishShaders(large)
        var few = draft(large.map { .wholeShader($0.name) })
        few.license = "MIT"
        check(problems(few, heavy)[.items] != nil, "twelve large files are more than one request holds")
        few.items = Array(few.items.prefix(10))
        check(problems(few, heavy).isEmpty, "ten are not: \(problems(few, heavy))")
        let small = try poster(20, 30)
        let full = try few.submission(in: heavy, handle: "ada", poster: small + Data(count: 1_048_576 - small.count))
        let size = try JSONEncoder().encode(full).count
        check(size <= 9 * 1024 * 1024, "with the largest poster they are a request the platform reads: \(size)")
    }

    // MARK: - Source

    private static func source(_ check: Check) throws {
        func problem(_ text: String) -> String? { PublishSource.problem(in: Data(text.utf8)) }
        for bad in ["#include <metal_stdlib>", "  #  include \"a.h\"", "#\\\ninclude <x>", "%:include <x>", "??=include <x>",
                    "#/**/include <x>", "#import <x>", "#inc??/\nlude <x>", "#include_next <x>", "#embed \"x\"",
                    "#if __has_include(<x>)", "_Prag\\\nma(\"x\")", "_Pragma(\"x\")", "#inc\\  \r\nlude <x>",
                    "a\0b", "// lerp-data: image:me", "  //  lerp-data: splat:room", "x\n// LERP-DATA: Image:me"] {
            check(problem(bad) != nil, "\(bad.debugDescription) is refused")
        }
        for good in ["#define A 1", "#if A\n#endif", "#pragma mark - x", "// lerp-data: clock", "float included;",
                     "// include this", "// not lerp-data: image:x"] {
            check(problem(good) == nil, "\(good.debugDescription) is accepted, not \(problem(good) ?? "")")
        }
        check(PublishSource.problem(in: Data([0x2F, 0x2F, 0xC3, 0x28])) != nil, "bytes that are not UTF-8 are refused")

        check(PublishSource.presetNames(in: "// lerp-preset: \"Two Words\" a=1\r\n//lerp-preset: One a=1\n// lerp-preset: None\n")
              == ["Two Words", "One"], "presets as the platform finds them")

        let mac = shaders(mine("photo", metal([], "// lerp-data: image:me")), mine("scan", metal([], "// lerp-data: splat:me")),
                          mine("kit", metal([], "#include <metal_stdlib>")), mine("夜", sign), mine("my sign", sign),
                          mine("my-sign", sign + "// other\n"))
        for (name, said) in [("photo", "Needs an image"), ("scan", "Needs a capture"), ("kit", "Can’t use #include or #import")] {
            check(problems(draft([.wholeShader(name)]), mac)[.item(.wholeShader(name))] == said, "\(name) says why")
        }
        check(problems(draft(looks("夜/*")), mac)[.item(look("夜/*"))] != nil, "a name with no Latin letters is refused")
        check(problems(draft(looks("gone/*")), mac)[.item(look("gone/*"))] == "Not on this Mac", "so is a missing shader")
        check(problems(draft(looks("my sign/*", "my-sign/*")), mac)[.items] != nil, "two files cannot share a name")
        check(problems(draft(looks("my sign/Pink", "my sign/Green")), mac)[.items] == nil, "two looks of one file can")
    }

    // MARK: - License

    private static func license(_ check: Check) throws {
        let id = LerpCollectionID("ada/signs")!
        let mac = shaders(mine("plain", sign), mine("free", metal([], "// lerp-license: CC0-1.0")),
                          mine("either", metal([], "// lerp-license: MIT OR Apache-2.0")),
                          mine("wrong", metal([], "// lerp-license: Mine")),
                          LerpShader(name: id.shaderName("theirs"), source: metal([], "// theirs"),
                                     origin: .downloaded(from: id, title: "Signs"), url: nil),
                          LerpShader(name: id.shaderName("shared"), source: metal([], "// lerp-license: CC-BY-4.0"),
                                     origin: .downloaded(from: id, title: "Signs"), url: nil))
        var draft = draft(looks("water/*"))
        check(!draft.asksLicense(in: mac) && problems(draft, mac).isEmpty, "built-in looks need none")
        check(draft.licenseExpression(in: mac).map(SPDXExpression.isValid) == true, "and still send one the platform takes")

        draft.items = looks("free/*")
        check(!draft.asksLicense(in: mac) && draft.licenseExpression(in: mac) == "CC0-1.0", "a file's own is used")

        draft.items = looks("water/*", "plain/*")
        check(draft.asksLicense(in: mac) && draft.license == nil, "a file without one asks, and nothing is chosen")
        check(problems(draft, mac)[.license] != nil && draft.licenseExpression(in: mac) == nil, "nor sent until it is")
        draft.license = "MIT"
        check(problems(draft, mac).isEmpty && draft.licenseExpression(in: mac) == "MIT", "then it is the one sent")

        draft.items = looks("free/*", "either/*", "plain/*")
        check(draft.licenseExpression(in: mac) == "CC0-1.0 AND (MIT OR Apache-2.0) AND MIT",
              "several are all named: \(draft.licenseExpression(in: mac) ?? "nil")")
        check(SPDXExpression.isValid(draft.licenseExpression(in: mac)!), "in valid SPDX")

        draft.items = looks("wrong/*")
        check(problems(draft, mac)[.item(look("wrong/*"))] != nil && !draft.asksLicense(in: mac),
              "a malformed one is the author's to fix, not the popup's to replace")
        draft.items = [.wholeShader(id.shaderName("theirs"))]
        check(problems(draft, mac)[.item(draft.items[0])] != nil && !draft.asksLicense(in: mac),
              "someone else's shader cannot be licensed by this user")
        let edited = shaders(mine(id.shaderName("theirs"), metal([], "// theirs, brighter")))
        check(problems(draft, edited)[.item(draft.items[0])] != nil, "nor can an edited copy of it")
        draft.items = [.wholeShader(id.shaderName("shared"))]
        check(problems(draft, mac).isEmpty, "but one that is shared can be: \(problems(draft, mac))")
        draft.kind = .screensaver
        check(problems(draft, mac)[.item(draft.items[0])] != nil, "in a collection, not as one's own screensaver")
        check(PublishDraft.licenses.allSatisfy { SPDXExpression.isValid($0.spdx) }, "every choice is SPDX")
    }

    // MARK: - Screensavers

    private static func screensaver(_ check: Check) throws {
        let mac = shaders(mine("sign", metal(["Pink"], "// lerp-license: MIT")), mine("water-copy", water))
        check(problems(draft(looks("sign/*"), .screensaver), mac).isEmpty, "a personal shader is one")
        check(problems(draft(looks("sign/Pink"), .screensaver), mac)[.items] != nil, "one of its looks is not")
        check(problems(draft(looks("sign/*", "hill/*"), .screensaver), mac)[.items] != nil, "nor are two")
        for name in ["water/*", "water-copy/*"] {
            check(problems(draft(looks(name), .screensaver), mac)[.item(look(name))] != nil, "\(name) is not the user's own")
        }
    }

    // MARK: - Posters

    private static func posterRule(_ check: Check) throws {
        let mac = shaders(mine("mine", metal([], "// lerp-requires: minecraft", "// lerp-license: MIT")))
        for cover in ["gate/*", "mine/*", "window/*"] {
            var draft = draft(looks(cover, "hill/*"))
            check(problems(draft, mac)[.poster] != nil, "the still of \(cover) is not uploaded")
            draft.hasImage = true
            check(problems(draft, mac)[.poster] == nil, "an image in its place is")
            draft.hasImage = false
            draft.items.reverse()
            check(problems(draft, mac)[.poster] == nil, "or another cover")
        }
        check(problems(draft(looks("statue/*")), mac)[.poster] == nil, "a built-in capture may be drawn")
        do {
            _ = try draft(looks("gate/*")).submission(in: mac, handle: "ada", poster: poster(20, 30))
            check(false, "a Minecraft still was made into a submission")
        } catch is PublishError {}
    }

    private static func crop(_ check: Check) throws {
        for size in [CGSize(width: 4000, height: 3000), CGSize(width: 640, height: 960), CGSize(width: 101, height: 997)] {
            var crop = PublishPoster.Crop(of: size)
            func whole(_ what: String) {
                let part = crop.pixels, bounds = CGRect(origin: .zero, size: size)
                check(part.width * 3 == part.height * 2 && part == part.integral, "\(size) \(what): \(part) is 2:3 in whole pixels")
                check(bounds.insetBy(dx: -0.01, dy: -0.01).contains(crop.rect) && bounds.contains(part),
                      "\(size) \(what): \(part) is inside")
            }
            whole("as opened")
            check(abs(crop.rect.midX - size.width / 2) < 0.01 && abs(crop.rect.midY - size.height / 2) < 0.01, "\(size) starts centred")
            crop.move(by: CGSize(width: 1e5, height: -1e5)); whole("pushed out")
            crop.scale(by: 0.5); whole("smaller")
            crop.scale(by: 0.0001); whole("smallest")
            check(crop.rect.width >= 60, "\(size) never shrinks to nothing")
            for (right, bottom) in [(true, true), (true, false), (false, true), (false, false)] {
                let still = CGPoint(x: right ? crop.rect.minX : crop.rect.maxX, y: bottom ? crop.rect.minY : crop.rect.maxY)
                crop.pull(right: right, bottom: bottom, to: CGPoint(x: right ? 1e5 : -1e5, y: bottom ? 1e5 : -1e5))
                whole("pulled")
                let now = CGPoint(x: right ? crop.rect.minX : crop.rect.maxX, y: bottom ? crop.rect.minY : crop.rect.maxY)
                check(hypot(now.x - still.x, now.y - still.y) < 0.01, "\(size) the far corner stays put")
                crop.scale(by: 0.5)
            }
            crop.scale(by: 1e5); whole("largest")
            check(abs(crop.rect.width - PublishPoster.Crop(of: size).rect.width) < 0.01, "\(size) grows back to all of it")
        }
    }

    /// Pixels nothing can compress, so that quality has to give.
    private static func noise(_ width: Int, _ height: Int) -> CGImage {
        var state: UInt64 = 7
        let bytes = (0..<width * height * 4).map { _ -> UInt8 in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 40)
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    private static func poster(_ width: Int, _ height: Int) throws -> Data {
        let image = noise(width, height)
        return try PublishPoster.jpeg(image, crop: .init(of: CGSize(width: width, height: height)))
    }

    private static func posterBytes(_ check: Check) throws {
        for (width, height, out) in [(3000, 2400, (1024, 1536)), (640, 960, (640, 960)), (301, 400, (266, 399))] {
            let data = try poster(width, height)
            let size = PublishPoster.size(of: data)
            check(size?.width == out.0 && size?.height == out.1, "\(width)×\(height) comes out \(String(describing: size))")
            check(data.count <= 1_048_576, "\(width)×\(height) is \(data.count) bytes")
            check(PublishPoster.problem(in: data) == nil, "\(width)×\(height): \(PublishPoster.problem(in: data) ?? "")")
            check(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width
                  == out.0, "\(width)×\(height) still opens")
        }
        let small = try poster(20, 30)
        check(PublishPoster.problem(in: small + Data(count: 1_048_576 - small.count)) == nil, "1 MiB exactly")
        check(PublishPoster.problem(in: small + Data(count: 1_048_577 - small.count)) != nil, "a byte over 1 MiB")
        check(PublishPoster.problem(in: Data("GIF89a".utf8)) != nil, "something else is not a poster")
    }

    private static func metadata(_ check: Check) throws {
        // As a phone writes one: on its side, and saying where it was.
        let photo = NSMutableData()
        let file = CGImageDestinationCreateWithData(photo, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, noise(900, 600), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret-comment"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "secret-camera"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "secret-city"],
        ] as CFDictionary)
        check(CGImageDestinationFinalize(file), "the photo is written")
        func properties(_ data: Data) -> [CFString: Any] {
            CGImageSourceCreateWithData(data as CFData, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        }
        let before = photo as Data
        check(properties(before)[kCGImagePropertyGPSDictionary] != nil && before.range(of: Data("secret-camera".utf8)) != nil,
              "the photo has metadata to lose")
        check(PublishPoster.bare(before).map { properties($0)[kCGImagePropertyGPSDictionary] == nil } == true,
              "stripping alone takes out the location")

        guard let image = PublishPoster.image(CGImageSourceCreateWithData(before as CFData, nil)) else {
            return check(false, "the photo opens")
        }
        check(image.width == 600 && image.height == 900, "a turned photo is turned back: \(image.width)×\(image.height)")
        let after = try PublishPoster.jpeg(image, crop: .init(of: CGSize(width: image.width, height: image.height)))
        let left = properties(after)
        check(left[kCGImagePropertyGPSDictionary] == nil && left[kCGImagePropertyIPTCDictionary] == nil
              && left[kCGImagePropertyOrientation] == nil, "none of it is left: \(left)")
        check(after.range(of: Data("secret".utf8)) == nil && after.range(of: Data("Exif".utf8)) == nil, "nor its bytes")
        check(PublishPoster.problem(in: after) == nil, "and the poster may be sent")

        // The same picture with a location put back is caught on the way out.
        let exif: [UInt8] = [0xFF, 0xE1, 0, 8] + Array("Exif".utf8) + [0, 0]
        check(PublishPoster.problem(in: after.prefix(2) + Data(exif) + after.dropFirst(2)) != nil, "metadata is refused")
    }

    // MARK: - Submissions

    private static func submission(_ check: Check) throws {
        let mac = shaders(mine("My Sign", sign))
        var draft = draft(looks("My Sign/Pink", "water/*", "My Sign/Green"))
        draft.title = "  Neon Nights\n"
        draft.summary = "Signs over water."
        draft.license = "MIT"
        let poster = try poster(20, 30)
        let made = try draft.submission(in: mac, handle: "ada", poster: poster)
        let picture = PortableReference.digest(poster), file = PortableReference.digest(Data(sign.utf8))
        check(Set(made.uploads.keys) == [picture, file], "exactly the poster and one copy of the file go up")
        check(made.uploads.allSatisfy { digest, text in
            Data(base64Encoded: text).map(PortableReference.digest) == digest
        }, "each under the hash of its bytes")

        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? NSDictionary
        check(json?.isEqual([
            "kind": "collection", "slug": "neon-nights", "title": "Neon Nights", "summary": "Signs over water.",
            "license": "MIT", "poster": picture,
            "items": [
                ["title": "My Sign · Pink", "shader": "my-sign", "preset": "Pink", "source": file],
                ["title": "Water", "shader": "water", "preset": "*", "source": NSNull()],
                ["title": "My Sign · Green", "shader": "my-sign", "preset": "Green", "source": file],
            ],
            "uploads": [picture: poster.base64EncodedString(), file: Data(sign.utf8).base64EncodedString()],
        ] as NSDictionary) == true, "the JSON is the contract's: \(String(describing: json))")

        draft.slug = ""
        do {
            _ = try draft.submission(in: mac, handle: "ada", poster: poster)
            check(false, "a draft with a problem was made into a submission")
        } catch is PublishError {}

        check(PublishDraft.link(to: .init(.collection, LerpCollectionID("ada/neon-nights")!)).absoluteString
              == "https://lerping.codyh.xyz/c/ada/neon-nights", "a collection's link")
        check(PublishDraft.link(to: .init(.screensaver, LerpCollectionID("ada/sign")!)).absoluteString
              == "https://lerping.codyh.xyz/s/ada/sign", "a screensaver's link")
    }

    private static func updating(_ check: Check) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lerp-publish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = shaders(mine("My Sign", sign))
        var draft = draft(looks("My Sign/Pink", "water/*"))
        draft.summary = "Signs."
        draft.license = "MIT"
        let made = try draft.submission(in: mac, handle: "ada", poster: poster(20, 30))
        let id = Community.ListingID(.collection, LerpCollectionID("ada/neon-nights")!)

        let sent = PublishSent(folder: folder.appendingPathComponent("Submissions"))
        check(try sent.submission(of: id) == nil, "nothing was sent yet")
        try sent.save(made, as: id)
        check(try sent.submission(of: id) == made, "what was sent is kept")
        check(try sent.submission(of: .init(.screensaver, id.path)) == nil, "for that listing alone")

        func open(_ shaders: PublishShaders) -> PublishDraft {
            PublishDraft(updating: id, title: made.title, summary: made.summary, license: made.license,
                         items: made.items, in: shaders)
        }
        var again = draft
        again.updating = id
        check(open(mac) == again, "and opens as it was: \(open(mac))")
        check(problems(open(mac), mac).isEmpty, "ready to send")

        let edited = shaders(mine("My Sign", sign + "// brighter\n"))
        check(keys(open(edited).items) == "My Sign/Pink water/*", "an edited file is still that shader")
        check(open(edited).items.first.flatMap(edited.item(for:))?.source != made.items[0].source, "and goes up as it is now")

        let without = open(shaders())
        check(problems(without, shaders())[.item(without.items[0])] == "Not on this Mac",
              "a deleted one says so: \(keys(without.items))")
    }
}
