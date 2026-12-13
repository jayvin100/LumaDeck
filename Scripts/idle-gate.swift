#!/usr/bin/swift
// Run Scripts/idle-gate.swift -- executable [arguments ...] for each measurement.
// Keep display brightness fixed separately. A preflight cannot detect every
// other workload, enforce display conditions or certify an entire timed run.
import Foundation
import Darwin
import IOKit
import IOKit.ps

func log(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

func abortGate(_ reason: String) -> Never {
    log("Idle gate stopped. " + reason)
    exit(1)
}

struct Ticks {
    let counters: [UInt32]
    init() {
        var load = host_cpu_load_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { ptr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, ptr, &size)
            }
        }
        guard status == KERN_SUCCESS else { abortGate("CPU counters unavailable.") }
        let t = load.cpu_ticks
        counters = [t.0, t.1, t.2, t.3]
    }

    func idle(since previous: Ticks) -> Double {
        let delta = zip(counters, previous.counters).map { Double($0 &- $1) }
        let sum = delta.reduce(0, +)
        guard sum > 0 else { abortGate("CPU counters stalled.") }
        return 100 * delta[Int(CPU_STATE_IDLE)] / sum
    }
}

// The AGX registry field is device-specific. Never substitute 0 if missing.
func gpuUse() -> Double {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
    guard service != 0 else { abortGate("AGXAccelerator unavailable.") }
    defer { IOObjectRelease(service) }
    guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                      kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
          let number = stats["Device Utilization %"] as? NSNumber,
          (0.0...100.0).contains(number.doubleValue) else {
        abortGate("GPU utilization unavailable.")
    }
    return number.doubleValue
}

func activeJobs() -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-A", "-o", "pid=,%cpu=,comm="]
    let pipe = Pipe()
    process.standardOutput = pipe
    do { try process.run() } catch { abortGate("Process inventory unavailable.") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, !data.isEmpty else { abortGate("Process inventory failed.") }
    let compilers: Set<String> = ["xcodebuild", "swift-build", "swift-test", "swift-frontend",
                                  "swiftc", "clang", "clang++", "cc1", "rustc", "cargo", "ninja",
                                  "metal", "metallib", "cmake", "make", "ffmpeg", "xctrace"]
    // Never print process names, command lines or user-specific paths.
    var seen = 0
    for row in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let fields = row.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
        guard fields.count == 3, let pid = Int32(fields[0]), let cpu = Double(fields[1]) else { continue }
        seen += 1
        if pid == getpid() || pid == process.processIdentifier { continue }
        let name = (String(fields[2]) as NSString).lastPathComponent
        if compilers.contains(name) || cpu > 50 || (name.contains("Simulator") && cpu > 5) { return true }
    }
    guard seen > 1 else { abortGate("Process inventory could not be parsed.") }
    return false
}

func requirePower() {
    guard let power = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let source = IOPSGetProvidingPowerSourceType(power)?.takeUnretainedValue(),
          source as String == kIOPSACPowerValue, !ProcessInfo.processInfo.isLowPowerModeEnabled else {
        abortGate("Requires AC power with Low Power Mode off.")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let checkOnly = arguments == ["--check-only"]
guard checkOnly || (arguments.count >= 2 && arguments.first == "--") else {
    abortGate("Usage: Scripts/idle-gate.swift -- executable [arguments ...] or --check-only")
}
let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("lumadeck-gpu-run.lock").path
let fd = open(lockPath, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { abortGate("Another run holds the lock or lock unavailable.") }

log("Checking 30 consecutive 1 s intervals. Keep brightness fixed and pause competing workloads.")
requirePower()
var previous = Ticks()
var streak = 0
var worstIdle = 100.0, peakGPU = 0.0
for tick in 1...120 {
    Thread.sleep(forTimeInterval: 1)
    let next = Ticks()
    let idle = next.idle(since: previous)
    previous = next
    let gpu = gpuUse()
    let thermalOK = ProcessInfo.processInfo.thermalState == .nominal
    let busy = activeJobs()
    requirePower()
    if idle >= 90 && gpu <= 10 && thermalOK && !busy {
        streak += 1
        worstIdle = min(worstIdle, idle)
        peakGPU = max(peakGPU, gpu)
        if streak == 30 { break }
    } else {
        if tick == 1 || tick % 10 == 0 || streak > 0 {
            log("Waiting. Idle \(Int(idle))%, GPU \(Int(gpu))%, nominal thermal \(thermalOK), busy jobs \(busy).")
        }
        streak = 0
        worstIdle = 100
        peakGPU = 0
    }
}
guard streak == 30 else { abortGate("No uninterrupted idle window in 120 samples. No run started.") }
log("Preflight passed. CPU idle ≥\(Int(worstIdle))%, GPU ≤\(Int(ceil(peakGPU)))%, nominal, AC, Low Power Mode off.")
if checkOnly { exit(0) }

// exec keeps the advisory lock held for the foreground benchmark's lifetime.
let argv = arguments.dropFirst().map { strdup($0) } + [nil]
argv.withUnsafeBufferPointer { _ = execvp(argv[0]!, $0.baseAddress!) }
abortGate("Could not start the requested command.")
