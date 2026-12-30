import Foundation
import simd
#if os(macOS)
import IOKit
import IOKit.hid
import notify
import os
import QuartzCore
#endif

/// How the Mac itself is being moved: its lid, its lean, and a knock on it or
/// on the desk. `.still` — an upright screen nobody is touching — is what every
/// render gets unless a host opts in, and what a Mac without the sensors reads.
public struct LerpMotion: Equatable, Sendable {
    /// Degrees between keyboard and screen; 0 when there is no such sensor.
    public var lid: Float = 0
    /// Degrees the lid has just been moved from where it was resting. Goes
    /// back to 0 over some seconds wherever the lid is left.
    public var lidTurn: Float = 0
    /// Gravity in the screen's own axes, in g: x right, y up, z out at the
    /// watcher. Shaking the Mac shows up in it, as it would in a glass of water.
    public var gravity = SIMD3<Float>(0, -1, 0)
    /// 0…1: jumps on a knock and rings away in about half a second.
    public var knock: Float = 0

    public init() {}
    public static let still = LerpMotion()
}

/// The sensors' raw readings made into `LerpMotion`. Pure in its inputs and
/// clock, so `LerpPreview --inputs-selftest` drives it with no sensor.
public struct LerpMotionFilter: Sendable {
    /// The lid sensor counts whole degrees; this rounds the steps off.
    static let lidResponse = 0.09
    static let lidRest = 8.0
    static let gravityResponse = 0.10
    static let knockRelease = 0.22
    /// Change between two readings 10 ms apart, in g: what a Mac on a desk does
    /// on its own, and what a hard knock does.
    static let knockFloor: Float = 0.012
    static let knockFull: Float = 0.25

    private var lidTarget: Float?
    private var lidFrom: Float = 0
    private var lidStamp = 0.0
    private var rest: Float = 0
    private var gravity: SIMD3<Float>?
    private var last = SIMD3<Float>.zero
    private var accelStamp = 0.0
    private var knock: Float = 0
    private var knockStamp = 0.0

    public init() {}

    private func lidNow(_ now: Double) -> Float {
        guard let lidTarget else { return 0 }
        return lidTarget + (lidFrom - lidTarget) * Float(exp(-max(0, now - lidStamp) / Self.lidResponse))
    }

    public mutating func lid(_ degrees: Float, at now: Double) {
        guard lidTarget != nil else {
            (lidTarget, lidFrom, rest, lidStamp) = (degrees, degrees, degrees, now)
            return
        }
        let current = lidNow(now)
        rest += (current - rest) * Float(1 - exp(-max(0, now - lidStamp) / Self.lidRest))
        (lidFrom, lidTarget, lidStamp) = (current, degrees, now)
    }

    /// `g` in the keyboard's axes: x right, y to the hinge, z up out of the
    /// keys, reading (0, 0, -1) flat on a desk.
    public mutating func acceleration(_ g: SIMD3<Float>, at now: Double) {
        guard let was = gravity else {
            (gravity, last, accelStamp) = (g, g, now)
            return
        }
        gravity = was + (g - was) * Float(1 - exp(-max(0, now - accelStamp) / Self.gravityResponse))
        let jolt = simd_length(g - last)
        let hit = min(1, max(0, jolt - Self.knockFloor) / (Self.knockFull - Self.knockFloor))
        let ringing = knock * Float(exp(-max(0, now - knockStamp) / Self.knockRelease))
        if hit > ringing { (knock, knockStamp) = (hit, now) }
        (last, accelStamp) = (g, now)
    }

    public func motion(at now: Double) -> LerpMotion {
        var out = LerpMotion()
        out.lid = lidNow(now)
        out.lidTurn = lidTarget == nil ? 0 : out.lid - rest
        out.knock = knock * Float(exp(-max(0, now - knockStamp) / Self.knockRelease))
        guard let g = gravity else { return out }
        guard lidTarget != nil else {
            // No lid sensor (M1): how far the screen leans back is unknown,
            // but a lean to one side is the same for keyboard and screen.
            let x = simd_clamp(g.x, -1, 1)
            out.gravity = SIMD3(x, -(1 - x * x).squareRoot(), 0)
            return out
        }
        // The screen's up and out, in the keyboard's axes, at this lid angle.
        let angle = out.lid * .pi / 180
        out.gravity = SIMD3(g.x, simd_dot(g, SIMD3(0, -cos(angle), sin(angle))),
                            simd_dot(g, SIMD3(0, -sin(angle), -cos(angle))))
        return out
    }
}

#if os(macOS)
/// The MacBook's lid-angle sensor and accelerometer, read as HID devices.
/// Neither is a public API and neither asks for a permission or for root. Not
/// for the saver: its sandbox may not open HID devices, so it reads
/// `LerpMotionFeed` instead.
///
/// There is no on or off: asking for a reading turns the sensors on, and they
/// go off `linger` seconds after the last one was asked for. So they run
/// exactly while a picture that uses them is being drawn.
public final class LerpMotionSensors: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.hergenroeder.lerping", category: "motion")
    private static let accelInterval = 10_000   // µs
    private static let linger = 2.0

    private struct Shared: Sendable {
        var filter = LerpMotionFilter()
        var running = false
        var asked = 0.0
    }

    private let queue = DispatchQueue(label: "com.hergenroeder.lerping.motion", qos: .userInteractive)
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    // On `queue`.
    private var lid: IOHIDDevice?
    private var accel: IOHIDDevice?
    private var accelDriver: io_service_t = 0
    private var accelSeen = 0.0
    private let report = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    private var poll: DispatchSourceTimer?

    public init() {}
    // Never while running: the timer and the device both hold this object.
    deinit { report.deallocate() }

    public func motion(at now: Double = CACurrentMediaTime()) -> LerpMotion {
        let (motion, asleep) = shared.withLock { shared in
            shared.asked = now
            defer { shared.running = true }
            return (shared.filter.motion(at: now), !shared.running)
        }
        if asleep { queue.async { self.begin() } }
        return motion
    }

    private func begin() {
        guard poll == nil else { return }
        lid = Self.device(page: 0x20, usage: 0x8A)
        accel = Self.device(page: 0xFF00, usage: 3)
        if let lid, IOHIDDeviceOpen(lid, 0) != kIOReturnSuccess { self.lid = nil }
        if let device = accel {
            if IOHIDDeviceOpen(device, 0) == kIOReturnSuccess {
                accelDriver = Self.driver(page: 0xFF00, usage: 3)
                IOHIDDeviceRegisterInputReportCallback(device, report, 256, { context, _, _, _, _, bytes, length in
                    guard let context, length >= 18 else { return }
                    Unmanaged<LerpMotionSensors>.fromOpaque(context).takeUnretainedValue().received(bytes)
                }, Unmanaged.passUnretained(self).toOpaque())
                IOHIDDeviceSetDispatchQueue(device, queue)
                // Holds this object until the device has let go of the callback.
                IOHIDDeviceSetCancelHandler(device) { [self] in
                    IOHIDDeviceClose(device, 0)
                    _ = self
                }
                IOHIDDeviceActivate(device)
                accelSeen = CACurrentMediaTime()
                switchAccel(on: true)
            } else {
                accel = nil
            }
        }
        Self.log.notice("motion: on, lid \(self.lid != nil), accelerometer \(self.accel != nil)")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(4))
        timer.setEventHandler { self.tick() }
        timer.resume()
        poll = timer
    }

    private func end() {
        poll?.cancel()
        poll = nil
        if let lid { IOHIDDeviceClose(lid, 0) }
        lid = nil
        if let accel {
            switchAccel(on: false)
            IOHIDDeviceCancel(accel)
        }
        accel = nil
        if accelDriver != 0 { IOObjectRelease(accelDriver) }
        accelDriver = 0
        Self.log.notice("motion: off")
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let done = shared.withLock { shared in
            guard now - shared.asked > Self.linger else { return false }
            shared = Shared()
            return true
        }
        if done { return end() }
        if let lid {
            var bytes = [UInt8](repeating: 0, count: 8)
            var length = CFIndex(bytes.count)
            if IOHIDDeviceGetReport(lid, kIOHIDReportTypeFeature, 1, &bytes, &length) == kIOReturnSuccess, length >= 3 {
                let degrees = Float(UInt16(bytes[1]) | UInt16(bytes[2]) << 8)
                if degrees <= 360 { shared.withLock { $0.filter.lid(degrees, at: now) } }
            }
        }
        // The accelerometer is one switch for the whole Mac: when somebody
        // else (the playground, LerpPulse) turns it off, turn it back on.
        if accel != nil, now - accelSeen > 0.5 {
            accelSeen = now
            switchAccel(on: true)
        }
    }

    private func received(_ bytes: UnsafeMutablePointer<UInt8>) {
        func axis(_ at: Int) -> Float {
            let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) }
            return Float(Int32(bitPattern: raw)) / 65536
        }
        let g = SIMD3(axis(6), axis(10), axis(14))
        let now = CACurrentMediaTime()
        accelSeen = now
        shared.withLock { $0.filter.acceleration(g, at: now) }
    }

    private func switchAccel(on: Bool) {
        guard accelDriver != 0 else { return }
        for (key, value) in [("SensorPropertyReportingState", on ? 1 : 0), ("SensorPropertyPowerState", on ? 1 : 0),
                             ("ReportInterval", on ? Self.accelInterval : 0)] {
            let result = IORegistryEntrySetCFProperty(accelDriver, key as CFString, value as CFNumber)
            if result != kIOReturnSuccess {
                Self.log.error("motion: \(key, privacy: .public)=\(value) refused: \(result)")
            }
        }
    }

    private static func device(page: Int, usage: Int) -> IOHIDDevice? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDPrimaryUsagePageKey: page, kIOHIDPrimaryUsageKey: usage, kIOHIDTransportKey: "SPU",
        ] as CFDictionary)
        return (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first
    }

    private static func driver(page: Int, usage: Int) -> io_service_t {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"),
                                           &services) == kIOReturnSuccess else { return 0 }
        defer { IOObjectRelease(services) }
        while case let service = IOIteratorNext(services), service != 0 {
            func value(_ key: String) -> Int? {
                IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? Int
            }
            if value("PrimaryUsagePage") == page, value("PrimaryUsage") == usage { return service }
            IOObjectRelease(service)
        }
        return 0
    }
}

/// How motion reaches the saver, whose sandbox may not open the sensors but may
/// read any file and post a Darwin notification.
///
/// While a look that uses motion is on screen the saver posts `request` every
/// couple of seconds; LerpPulse reads the sensors for `lease` after each and
/// writes every reading over the same 40 bytes. Nobody asking, nothing running.
public enum LerpMotionLink {
    static let request = "com.hergenroeder.lerping.motion"
    static let renew = 2.0
    static let lease = 5.0
    /// A reading older than this is not live: LerpPulse is gone or not there.
    static let stale = 0.5

    struct Record {
        static let magic: UInt32 = 0x314F_4D4C   // "LMO1"
        var magic = Record.magic
        var pad: UInt32 = 0
        var stamp = 0.0
        var lid: Float = 0, lidTurn: Float = 0, x: Float = 0, y: Float = 0, z: Float = 0, knock: Float = 0
    }

    public static func file(in lerping: URL) -> URL { lerping.appendingPathComponent("motion.bin") }
}

/// The saver's end of `LerpMotionLink`. Main thread only, like the view it feeds.
public final class LerpMotionFeed {
    private let path: String
    private var descriptor: Int32 = -1
    private var asked = -Double.infinity

    public init(lerping folder: URL) { path = LerpMotionLink.file(in: folder).path }
    deinit { if descriptor >= 0 { close(descriptor) } }

    public func motion(at now: Double = CACurrentMediaTime()) -> LerpMotion {
        if now - asked >= LerpMotionLink.renew {
            asked = now
            notify_post(LerpMotionLink.request)
        }
        // Not there until LerpPulse has answered for the first time ever.
        if descriptor < 0 { descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW) }
        var record = LerpMotionLink.Record()
        let size = MemoryLayout<LerpMotionLink.Record>.size
        guard descriptor >= 0, pread(descriptor, &record, size, 0) == size,
              record.magic == LerpMotionLink.Record.magic, abs(now - record.stamp) < LerpMotionLink.stale,
              [record.lid, record.lidTurn, record.x, record.y, record.z, record.knock].allSatisfy(\.isFinite)
        else { return .still }
        var motion = LerpMotion()
        motion.lid = record.lid
        motion.lidTurn = record.lidTurn
        motion.gravity = SIMD3(record.x, record.y, record.z)
        motion.knock = record.knock
        return motion
    }
}

/// LerpPulse's end of `LerpMotionLink`.
public final class LerpMotionPublisher {
    private static let log = Logger(subsystem: "com.hergenroeder.lerping", category: "motion")
    private let url: URL
    private let sensors = LerpMotionSensors()
    private var token: Int32 = NOTIFY_TOKEN_INVALID
    private var expires = 0.0
    private var timer: DispatchSourceTimer?
    private var descriptor: Int32 = -1

    public init(lerping folder: URL) { url = LerpMotionLink.file(in: folder) }

    public func start() {
        notify_register_dispatch(LerpMotionLink.request, &token, .main) { [weak self] _ in self?.requested() }
    }

    private func requested() {
        expires = CACurrentMediaTime() + LerpMotionLink.lease
        guard timer == nil else { return }
        descriptor = open(url.path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            return Self.log.error("motion: cannot write \(self.url.path, privacy: .public): \(errno)")
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.publish() }
        timer.resume()
        self.timer = timer
    }

    private func publish() {
        let now = CACurrentMediaTime()
        guard now < expires else {
            timer?.cancel()
            timer = nil
            close(descriptor)
            descriptor = -1
            return
        }
        let motion = sensors.motion(at: now)
        var record = LerpMotionLink.Record(stamp: now, lid: motion.lid, lidTurn: motion.lidTurn, x: motion.gravity.x,
                                           y: motion.gravity.y, z: motion.gravity.z, knock: motion.knock)
        pwrite(descriptor, &record, MemoryLayout<LerpMotionLink.Record>.size, 0)
    }
}
#endif
