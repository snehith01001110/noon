import AppKit

/// PV1: an SVG as a picture. The system's code draws it, and a few hundred characters can
/// have it draw for hours or fill the memory, with no way to stop it. So it draws in a
/// process of its own: this app's executable again, which only reads the text, draws, answers
/// and ends, or is ended at its limits. The app itself never draws an SVG's shapes.
enum SVGDrawing {
    private static let argument = "--draw-svg"
    /// What one drawing may take: processor time, memory, and the time it is waited for.
    static let mostSeconds = 4.0, mostMemory: UInt64 = 512 * 1024 * 1024, mostWait = 20.0

    // MARK: In the app

    /// The drawing, `mostSide` pixels at most. Nil for one that can't be read or takes more
    /// than the limits. Cancelling ends the process.
    static func picture(_ text: String, mostSide: Int = 4096) async -> DecodedPicture? {
        let helper = Helper()
        let answer: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: helper.run(Data(text.utf8), mostSide: mostSide)) }
            }
        } onCancel: { helper.stop() }
        guard let answer, answer.count > 16 else { return nil }
        func number(_ at: Int) -> Double { Double(bitPattern: answer.dropFirst(at).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }) }
        let size = CGSize(width: number(0), height: number(8))
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let png = Data(answer.dropFirst(16))
        return await Task.detached(priority: .userInitiated) {
            DecodedPicture.decode(png, mostSide: mostSide).map { picture in
                picture.image.size = size
                return DecodedPicture(image: picture.image, pixels: size, animated: false)
            }
        }.value
    }

    private final class Helper: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false

        /// Blocks until the process ended.
        func run(_ text: Data, mostSide: Int) -> Data? {
            guard let executable = Bundle.main.executableURL else { return nil }
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = executable
            process.arguments = [SVGDrawing.argument, String(mostSide)]
            // Not what a debugger or a shell added to the app's own.
            process.environment = ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "LANG", "USER"].contains($0.key) }
            process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
            // One that ended early mustn't end the app with SIGPIPE.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let started = lock.withLock { () -> Bool in
                guard !stopped, (try? process.run()) != nil else { return false }
                self.process = process
                return true
            }
            guard started else { return nil }
            let late = DispatchWorkItem { [weak self] in self?.stop() }
            DispatchQueue.global().asyncAfter(deadline: .now() + SVGDrawing.mostWait, execute: late)
            DispatchQueue.global(qos: .userInitiated).async {
                try? input.fileHandleForWriting.write(contentsOf: text)
                try? input.fileHandleForWriting.close()
            }
            let answer = try? output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            late.cancel()
            lock.withLock { self.process = nil }
            return process.terminationReason == .exit && process.terminationStatus == 0 ? answer : nil
        }
        func stop() {
            lock.withLock {
                stopped = true
                if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    // MARK: In the process that draws

    /// First in `main`: draws and ends when this process was started for that, and returns
    /// at once in the app. No window, menu or Dock icon is made.
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == argument else { return }
        guard let mostSide = Int(arguments[2]), (1...8192).contains(mostSide) else { exit(2) }
        crashQuietly()
        let watch = Thread {
            while true {
                if footprint() > mostMemory || seconds() > mostSeconds { _exit(3) }
                usleep(10_000)
            }
        }
        watch.qualityOfService = .userInteractive
        watch.start()
        // Should the watch never get its turn.
        var limit = rlimit(rlim_cur: rlim_t(mostSeconds) + 4, rlim_max: rlim_t(mostSeconds) + 4)
        setrlimit(RLIMIT_CPU, &limit)
        guard let answer = draw(FileHandle.standardInput.readDataToEndOfFile(), mostSide: mostSide) else { exit(1) }
        try? FileHandle.standardOutput.write(contentsOf: answer)
        exit(0)
    }

    /// A drawing that crashes ends like one that can't be read. macOS would write a report
    /// under the app's name, and Noon would say at its next launch that it had quit itself.
    /// The handler has a stack of its own, for a crash that used this thread's up.
    static func crashQuietly() {
        let size = 64 * 1024
        var stack = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), ss_size: size, ss_flags: 0)
        sigaltstack(&stack, nil)
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { _ in _exit(4) }
        action.sa_flags = SA_ONSTACK
        for signal in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGSYS, SIGXCPU] { sigaction(signal, &action, nil) }
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : .max
    }
    private static func seconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// Its own width and height (two big-endian doubles), then the drawing as a PNG, twice
    /// its own size where the limit allows; a small icon larger, for it is shown larger.
    private static func draw(_ text: Data, mostSide: Int) -> Data? {
        guard let image = NSImage(data: text) else { return nil }
        let size = image.size, longest = max(size.width, size.height)
        guard size.width > 0, size.height > 0, longest.isFinite else { return nil }
        let scale = min(max(2, 512 / longest), CGFloat(mostSide) / longest)
        let pixels = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: pixels))
        guard let drawn = context.makeImage(), let png = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) else { return nil }
        var answer = Data()
        for side in [size.width, size.height] { withUnsafeBytes(of: Double(side).bitPattern.bigEndian) { answer.append(contentsOf: $0) } }
        return answer + png
    }
}
