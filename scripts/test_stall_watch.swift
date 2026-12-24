// The freeze of December 23: the process's idle worker threads had been suspended (Xcode's
// debugger was attached), the main thread waited for one of them, and the freeze detector, whose
// timer was served by the same threads, wrote nothing during the freeze or after it.
// scripts/test_stall_watch.sh compiles this against AtlasCore and checks both modes.
//
//   proof DATA_FOLDER SAMPLER healthy|suspended
import AtlasCore
import Darwin
import Foundation

let data = URL(fileURLWithPath: CommandLine.arguments[1]), mode = CommandLine.arguments[3]
let recorder = StallRecorder(dataDirectory: data, sampler: URL(fileURLWithPath: CommandLine.arguments[2]))
let watch = MainThreadWatchdog(report: { recorder.record($0) }, sample: { recorder.sample(during: $0) })

/// Whether a thread is a pool worker with nothing to do: parked in the kernel's worker call.
func isIdleWorker(_ thread: thread_act_t) -> Bool {
    var state = arm_thread_state64_t()
    var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
    let read = withUnsafeMutablePointer(to: &state) {
        $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &count) }
    }
    var info = Dl_info()
    guard read == KERN_SUCCESS, dladdr(UnsafeRawPointer(bitPattern: UInt(state.__pc)), &info) != 0, let name = info.dli_sname else { return false }
    return String(cString: name).contains("workq_kernreturn")
}

func suspendIdleWorkers() -> [thread_act_t] {
    var list: thread_act_array_t?, count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
    return (0..<Int(count)).map { list[$0] }.filter { thread in
        guard isIdleWorker(thread), thread_suspend(thread) == KERN_SUCCESS else { return false }
        if isIdleWorker(thread) { return true }
        thread_resume(thread)  // it woke in between
        return false
    }
}

func logged(_ words: String) -> Bool {
    ((try? String(contentsOf: recorder.directory.appendingPathComponent("runtime.log"), encoding: .utf8)) ?? "").contains(words)
}
/// The longest finished stall in the log, in seconds.
func length() -> Double? {
    ((try? String(contentsOf: recorder.directory.appendingPathComponent("runtime.log"), encoding: .utf8)) ?? "")
        .components(separatedBy: "main thread stalled ").dropFirst().compactMap { Double($0.prefix { $0.isNumber || $0 == "." }) }.max()
}
func sampled() -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: recorder.directory.path)) ?? []).contains { $0.hasPrefix("stall-") }
}

watch.start()
for number in 0..<12 { DispatchQueue.global(qos: number % 2 == 0 ? .userInitiated : .utility).async { usleep(50_000) } }
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

let begun = DispatchSemaphore(value: 0), over = DispatchSemaphore(value: 0)
let other = Thread {
    let held = mode == "suspended" ? suspendIdleWorkers() : []
    begun.signal()
    Thread.sleep(forTimeInterval: 3.5)
    let line = logged("main thread not answering for "), file = sampled()
    held.forEach { thread_resume($0) }
    print("\(mode): \(mode == "suspended" ? (held.isEmpty ? "no worker" : "workers") : "nothing") suspended")
    print("\(mode): told during the freeze: \(line)")
    print("\(mode): sampled during the freeze: \(file)")
    over.signal()
}
other.start()
begun.wait()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))  // nothing is wrong yet that can be seen
over.wait()  // the main thread, frozen for 3 s
RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
// Counted from the last ping, so a tenth of a second or two short of the 3 s; longer on a busy Mac.
print("\(mode): told its length afterwards: \(length().map { $0 >= 2.5 && $0 < 6 } ?? false)")
