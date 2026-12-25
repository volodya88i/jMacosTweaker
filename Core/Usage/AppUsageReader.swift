import Darwin
import Foundation
import IOKit

/// Energy, CPU, GPU and memory per app. One look costs about 7 ms on Mac16,8 with 960 processes and needs no root.
///
/// Without root the counters of other users' processes are off limits, so system daemons are missing here. Their GPU
/// time is not, because the registry shows it for everyone.
public final class AppUsageReader: AppUsageReading, @unchecked Sendable {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t

    private struct Known {
        let started: UInt64
        let parent: Int32
        let identity: AppIdentity
        let guest: String?
    }

    private let lock = NSLock()
    private let gpuPower: GPUPowerReader?
    private let secondsPerTick: Double
    private let responsible: Responsible?
    private var known: [Int32: Known] = [:]
    private var previous: [Int32: ProcessCounters] = [:]
    private var previousGPU: [UInt64: (pid: Int32, time: UInt64)] = [:]
    private var lastTime: TimeInterval?

    public init() {
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        secondsPerTick = (timebase.denom == 0 ? 1 : Double(timebase.numer) / Double(timebase.denom)) / 1e9
        // Private, but only a missing name is at stake: without it a helper is listed under its own name.
        responsible = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
            .map { unsafeBitCast($0, to: Responsible.self) }
        gpuPower = GPUPowerReader()
    }

    public func sample() -> AppUsageSnapshot? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            let counters = processes()
            let gpu = GPUClients.times()
            let gpuWatts = gpuPower?.sample()
            defer {
                previous = counters
                previousGPU = gpu
                lastTime = now
            }
            guard let lastTime, now > lastTime, !counters.isEmpty else { return nil }
            var times: [Int32: Double] = [:]
            for (client, entry) in gpu {
                // A client seen for the first time brings time from before this interval only if it was just missed.
                let before = previousGPU[client].map { $0.pid == entry.pid ? $0.time : 0 } ?? 0
                if entry.time > before { times[entry.pid, default: 0] += Double(entry.time - before) }
            }
            return UsageMath.apps(
                old: previous, new: counters, gpuTimes: times, gpuWatts: gpuWatts, seconds: now - lastTime,
                identity: { self.identity($0) }, guest: { self.known[$0]?.guest }
            )
        }
    }

    private func processes() -> [Int32: ProcessCounters] {
        let capacity = proc_listallpids(nil, 0) + 64
        guard capacity > 64 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let count = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, capacity * Int32(MemoryLayout<pid_t>.stride)) }
        var result: [Int32: ProcessCounters] = [:]
        result.reserveCapacity(Int(max(count, 0)))
        var alive = Set<Int32>()
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 {
            alive.insert(pid)
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard status == 0 else { continue }
            if known[pid]?.started != usage.ri_proc_start_abstime { known[pid] = describe(pid, started: usage.ri_proc_start_abstime) }
            result[pid] = ProcessCounters(
                started: usage.ri_proc_start_abstime, parent: known[pid]?.parent ?? 0,
                cpu: Double(usage.ri_user_time + usage.ri_system_time) * secondsPerTick,
                childCPU: Double(usage.ri_child_user_time + usage.ri_child_system_time) * secondsPerTick,
                energy: Double(usage.ri_energy_nj) / 1e9, memory: usage.ri_phys_footprint
            )
        }
        known = known.filter { alive.contains($0.key) }
        return result
    }

    /// Processes of other users have no counters, but can appear through their GPU time.
    private func identity(_ pid: Int32) -> AppIdentity? {
        if let entry = known[pid] { return entry.identity }
        let entry = describe(pid, started: 0)
        known[pid] = entry
        return entry?.identity
    }

    private func describe(_ pid: Int32, started: UInt64) -> Known? {
        guard let path = Self.path(of: pid) else { return nil }
        let owner = responsible?(pid) ?? pid
        let identity = AppGrouping.identity(path: path, responsible: owner > 0 && owner != pid ? Self.path(of: owner) : nil)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let parent = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? Int32(info.pbi_ppid) : 0
        return Known(started: started, parent: parent, identity: identity, guest: AppGrouping.isGuest(path: path, of: identity) ? AppGrouping.fileName(path) : nil)
    }

    private static func path(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        return length > 0 ? String(decoding: buffer.prefix(length), as: UTF8.self) : nil
    }
}

/// GPU time per client from the registry: each program that uses the GPU is a child of the accelerator.
enum GPUClients {
    static func times() -> [UInt64: (pid: Int32, time: UInt64)] {
        var result: [UInt64: (pid: Int32, time: UInt64)] = [:]
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(accelerators) }
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS,
                      let creator = property(client, "IOUserClientCreator") as? String, let pid = pid(from: creator),
                      let usage = property(client, "AppUsage") as? [[String: Any]] else { continue }
                result[id] = (pid, usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) })
            }
        }
        return result
    }

    /// "pid 416, WindowServer"
    static func pid(from creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        return Int32(creator.dropFirst(4).prefix { $0.isNumber })
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// The GPU's power from IOReport's energy counter. Subscribes to that one channel: reading the whole group takes 3 ms.
final class GPUPowerReader: @unchecked Sendable {
    private typealias CopyGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Create = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias Samples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Text = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Integer = @convention(c) (CFDictionary, Int32) -> Int64

    private let subscription: OpaquePointer
    private let channels: CFMutableDictionary
    private let samples: Samples
    private let value: Integer
    private let joules: Double
    private var previous: (energy: Int64, time: TimeInterval)?

    init?() {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: type) } }
        guard let copy = symbol("IOReportCopyChannelsInGroup", as: CopyGroup.self),
              let create = symbol("IOReportCreateSubscription", as: Create.self),
              let samples = symbol("IOReportCreateSamples", as: Samples.self),
              let name = symbol("IOReportChannelGetChannelName", as: Text.self),
              let unit = symbol("IOReportChannelGetUnitLabel", as: Text.self),
              let value = symbol("IOReportSimpleGetIntegerValue", as: Integer.self),
              let group = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let rows = (group as NSDictionary)["IOReportChannels"] as? [CFDictionary],
              let row = rows.first(where: { name($0)?.takeUnretainedValue() as String? == "GPU Energy" }),
              let scale = Self.joules(unit: unit(row)?.takeUnretainedValue() as String?),
              let wanted = (group as NSDictionary).mutableCopy() as? NSMutableDictionary else { return nil }
        wanted["IOReportChannels"] = [row]
        var output: Unmanaged<CFMutableDictionary>?
        guard let created = create(nil, wanted as CFMutableDictionary, &output, 0, nil), let subscribed = output?.takeRetainedValue() else { return nil }
        subscription = created
        channels = subscribed
        joules = scale
        self.samples = samples
        self.value = value
    }

    static func joules(unit: String?) -> Double? {
        switch unit?.trimmingCharacters(in: .whitespaces) {
        case "mJ": 1e-3
        case "uJ": 1e-6
        case "nJ": 1e-9
        default: nil
        }
    }

    /// Watts since the last call, nil on the first.
    func sample() -> Double? {
        guard let sample = samples(subscription, channels, nil)?.takeRetainedValue(),
              let row = ((sample as NSDictionary)["IOReportChannels"] as? [CFDictionary])?.first else { return nil }
        let now = ProcessInfo.processInfo.systemUptime, energy = value(row, 0)
        defer { previous = (energy, now) }
        guard let previous, now > previous.time, energy >= previous.energy else { return nil }
        return Double(energy - previous.energy) * joules / (now - previous.time)
    }
}
