import Foundation
import SimpaneCore

/// Folds an iPhone Duo and follows which of its screens is in use.
///
/// The hinge has no CoreSimulator API in Xcode 27.2. Like Xcode's Device Hub, simpane sends the
/// hinge angle as a HID vendor event from inside the simulator: a small helper, built on first
/// use with the iOS Simulator SDK and started with `simctl spawn`, reads commands on stdin.
/// Which screen is in use comes from SpringBoard's `DisplayContentMode` log, so a fold made in
/// Device Hub is followed too.
///
/// The helper and the log predicate are adapted from serve-sim's SimDuoHID/main.m and
/// duo-state.ts (Apache-2.0, © Evan Bacon).
final class DuoController: @unchecked Sendable {
    let udid: String
    private let lock = NSLock()
    private var panel: DuoPanel = .cover
    private var angle: Double = FoldPose.closed.degrees
    private var helper: Process?, helperInput: FileHandle?, helperOutput: FileHandle?
    private var watcher: Process?
    private var turns: [DuoPanel: Int] = [:]
    private var polling = false
    private var listeners: [@Sendable (DuoPanel) -> Void] = []
    private var turnListeners: [@Sendable () -> Void] = []

    init(udid: String) { self.udid = udid }
    deinit { stop() }

    var current: DuoPanel { lock.withLock { panel } }
    /// The screen whose picture simpane last drew. Touches go there: SpringBoard's log can lag
    /// behind the hinge (it drifts on its own when no helper holds it), the picture cannot.
    private var shownPanel: DuoPanel?
    func noteShown(_ shown: DuoPanel) {
        lock.withLock {
            shownPanel = shown
            // A fresh simulator logs no fold, and its hinge may rest open: the picture tells the pose.
            if helper?.isRunning != true {
                if shown == .inner, angle < 90 { angle = FoldPose.open.degrees }
                if shown == .cover, angle >= 90 { angle = FoldPose.closed.degrees }
            }
        }
    }
    var touchPanel: DuoPanel { lock.withLock { shownPanel ?? panel } }
    /// Quarter turns counterclockwise that stand this screen upright.
    func turns(for screen: DuoPanel) -> Int { lock.withLock { turns[screen] ?? 0 } }
    var pose: FoldPose? { lock.withLock { FoldPose.allCases.first { $0.degrees == angle } } }

    /// Called on a background queue whenever the screen in use changes, and once at once.
    func observe(_ listener: @escaping @Sendable (DuoPanel) -> Void) {
        let now = lock.withLock { listeners.append(listener); return panel }
        listener(now)
    }

    /// Called on a background queue when the screen in use turns between portrait and landscape.
    func observeTurns(_ listener: @escaping @Sendable () -> Void) { lock.withLock { turnListeners.append(listener) } }

    private func set(_ next: DuoPanel) {
        let notify: [@Sendable (DuoPanel) -> Void] = lock.withLock {
            // A fold made elsewhere (Device Hub, or before simpane started): the angle follows the screen.
            if next == .inner, angle < 90 { angle = FoldPose.open.degrees }
            if next == .cover, angle >= 90 { angle = FoldPose.closed.degrees }
            guard panel != next else { return [] }
            panel = next
            return listeners
        }
        for listener in notify { listener(next) }
    }

    // MARK: Following SpringBoard

    private static let predicate = "process == \"SpringBoard\" AND category == \"DisplayContentMode\" AND (eventMessage CONTAINS \".cover:pri\" OR eventMessage CONTAINS \".inner:pri\")"

    /// Reads where the screen stands since this boot, then follows it.
    func start() {
        DispatchQueue.global(qos: .utility).async { [self] in
            if let earlier = try? Shell.run("/usr/bin/xcrun", ["simctl", "spawn", udid, "log", "show", "--last", "boot", "--style", "compact", "--predicate", Self.predicate], timeout: 20),
               let last = earlier.split(separator: "\n").reversed().lazy.compactMap({ DuoPanel.primary(inLogLine: String($0)) }).first {
                set(last)
            }
        }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "spawn", udid, "log", "stream", "--style", "compact", "--predicate", Self.predicate]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        let partial = Locked(Data())
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let lines: [String] = partial.update { buffer in
                buffer.append(data)
                var out: [String] = []
                while let newline = buffer.firstIndex(of: 10) {
                    out.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                    buffer = Data(buffer[(newline + 1)...])
                }
                return out
            }
            for line in lines { if let panel = DuoPanel.primary(inLogLine: line) { self?.set(panel) } }
        }
        guard (try? process.run()) != nil else { return }
        lock.withLock { watcher = process; polling = true }
        pollOrientation()
    }

    /// The picture turns with the screen's UI orientation, which nothing announces: ask once a second.
    private func pollOrientation() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.lock.withLock({ self.polling }) else { return }
            if let text = try? Shell.run("/usr/bin/xcrun", ["simctl", "io", self.udid, "enumerate"], timeout: 5) {
                let next = DuoPanel.turns(inEnumeration: text)
                let notify: [@Sendable () -> Void] = self.lock.withLock {
                    guard !next.isEmpty, next[self.panel] != self.turns[self.panel] || next != self.turns else { return [] }
                    let changed = (next[self.panel] ?? 0) != (self.turns[self.panel] ?? 0)
                    self.turns = next
                    return changed ? self.turnListeners : []
                }
                for listener in notify { listener() }
            }
            self.pollOrientation()
        }
    }

    func stop() {
        let (w, h, input) = lock.withLock { () -> (Process?, Process?, FileHandle?) in
            defer { watcher = nil; helper = nil; helperInput = nil; helperOutput = nil; polling = false }
            return (watcher, helper, helperInput)
        }
        if let w, w.isRunning { w.terminate() }
        try? input?.close()
        if let h, h.isRunning { h.terminate() }
    }

    // MARK: Folding

    /// Moves the hinge to `pose` over 0.8 s, as Device Hub does. Blocks until the helper answers.
    func fold(to pose: FoldPose) throws {
        let from = lock.withLock { angle }
        try send(String(format: "sweep %.1f %.1f 800", from, pose.degrees))
        lock.withLock { angle = pose.degrees }
        // SpringBoard confirms a moment later; until then the angle tells.
        set(pose.panel)
    }

    private func send(_ command: String) throws {
        try lock.withLock {
            let starting = helper?.isRunning != true
            if starting {
                let executable = try Self.helperExecutable()
                let process = Process(), stdin = Pipe(), stdout = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                process.arguments = ["simctl", "spawn", udid, executable.path]
                process.standardInput = stdin; process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice
                try process.run()
                helper = process; helperInput = stdin.fileHandleForWriting; helperOutput = stdout.fileHandleForReading
            }
            guard let input = helperInput, let output = helperOutput else { throw Failure("The fold helper did not start") }
            try input.write(contentsOf: Data((command + "\n").utf8))
            var reply = Data()
            // A sweep takes 0.8 s. The helper's first start in a new simulator is slower: the simulator
            // checks the new binary first, which took over 12 s in a VM.
            let deadline = Date().addingTimeInterval(starting ? 45 : 8)
            while Date() < deadline, reply.count < 64 {
                var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&descriptor, 1, Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0,
                      let byte = try output.read(upToCount: 1), let first = byte.first else { break }
                if first == 10 {
                    if String(decoding: reply, as: UTF8.self) == "OK" { return }
                    break
                }
                reply.append(first)
            }
            if let helper, helper.isRunning { helper.terminate() }
            helper = nil; helperInput = nil; helperOutput = nil
            throw Failure(reply.isEmpty ? "The simulator did not take the fold" : "The simulator refused the fold")
        }
    }

    /// Builds the helper for this Xcode's iOS Simulator SDK once, and keeps it in the cache.
    static func helperExecutable() throws -> URL {
        let sdk = try Shell.run("/usr/bin/xcrun", ["--sdk", "iphonesimulator", "--show-sdk-path"], timeout: 30)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sdk.isEmpty else { throw Failure("No iOS Simulator SDK; install Xcode's iOS platform to fold the iPhone Duo") }
        let key = String(format: "%08x", UInt32(truncatingIfNeeded: (sdk + helperSource).hashValueStable))
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("simpane", isDirectory: true)
        let binary = dir.appendingPathComponent("duo-hid-\(key)")
        if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("duo-hid-\(key).m")
        try Data(helperSource.utf8).write(to: source)
        _ = try Shell.run("/usr/bin/xcrun", ["--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=15.0",
                                              "-isysroot", sdk, "-fobjc-arc", "-framework", "Foundation", "-Wl,-adhoc_codesign",
                                              "-o", binary.path, source.path], timeout: 120)
        try? FileManager.default.removeItem(at: source)
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw Failure("Could not build the fold helper") }
        return binary
    }

    /// Runs inside the simulator. One command per line on stdin, OK or ERROR per line on stdout:
    /// `sweep FROM TO MILLISECONDS` moves the hinge in steps of about 16 ms, eased out.
    static let helperSource = #"""
    // Adapted from serve-sim's Sources/SimDuoHID/main.m (Apache-2.0, © Evan Bacon).
    #import <Foundation/Foundation.h>
    #import <dlfcn.h>
    #import <mach/mach_time.h>
    #import <objc/message.h>
    #import <objc/runtime.h>
    #import <math.h>
    #import <stdio.h>
    #import <unistd.h>

    @interface DuoServiceDelegate : NSObject
    @property NSDictionary *properties;
    @end
    @implementation DuoServiceDelegate
    - (id)propertyForKey:(NSString *)key forService:(id)service { return self.properties[key]; }
    - (BOOL)setProperty:(id)value forKey:(NSString *)key forService:(id)service { return YES; }
    - (id)copyEventMatching:(id)matching forService:(id)service { return nil; }
    - (BOOL)setOutputEvent:(id)event forService:(id)service { return YES; }
    - (void)notification:(uint32_t)type withProperty:(id)property forService:(id)service {}
    @end

    static void header(NSMutableData *data, uint32_t count, uint8_t type) {
        uint8_t bytes[] = {count & 255, (count >> 8) & 255, (count >> 16) & 255, type};
        [data appendBytes:bytes length:4];
    }
    static void string(NSMutableData *data, const char *text, BOOL key, BOOL last) {
        size_t length = strlen(text) + (key ? 1 : 0);
        header(data, (uint32_t)length, (key ? 8 : 9) | (last ? 0x80 : 0));
        [data appendBytes:text length:length];
        while (data.length % 4) { uint8_t zero = 0; [data appendBytes:&zero length:1]; }
    }
    // The vendor event Device Hub's hinge slider sends (usage page 0xff61, usage 0x5b).
    static NSData *hingePayload(double degrees) {
        NSMutableData *data = [NSMutableData data];
        header(data, 0xd3, 0);
        header(data, 4, 0x81);
        string(data, "provider", YES, NO); string(data, "com.apple.Virtualization.VirtualMachines", NO, NO);
        string(data, "source", YES, NO); string(data, "hinge-slider-control", NO, NO);
        string(data, "type", YES, NO); string(data, "range", NO, NO);
        string(data, "value", YES, NO); header(data, 0x3f, 0x84);
        [data appendBytes:&degrees length:sizeof(degrees)];
        return data;
    }
    static id service(uint32_t page, uint32_t usage) {
        Class cls = NSClassFromString(@"HIDVirtualEventService");
        if (!cls) return nil;
        id instance = [[cls alloc] init];
        DuoServiceDelegate *delegate = [DuoServiceDelegate new];
        delegate.properties = @{
            @"PrimaryUsagePage": @(page), @"PrimaryUsage": @(usage),
            @"DeviceUsagePairs": @[@{@"DeviceUsagePage": @(page), @"DeviceUsage": @(usage)}],
            @"Transport": @"CoreDevice", @"Product": @"simpane Duo HID",
            @"Built-In": @NO, @"VendorID": @0, @"ProductID": @0,
            @"VersionNumber": @0, @"ReportInterval": @8000,
        };
        objc_setAssociatedObject(instance, @selector(properties), delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL, id))objc_msgSend)(instance, sel_registerName("setDelegate:"), delegate);
        dispatch_queue_t queue = dispatch_queue_create("simpane.duo", DISPATCH_QUEUE_SERIAL);
        ((void (*)(id, SEL, id))objc_msgSend)(instance, sel_registerName("setDispatchQueue:"), queue);
        ((void (*)(id, SEL))objc_msgSend)(instance, sel_registerName("activate"));
        return ((uint64_t (*)(id, SEL))objc_msgSend)(instance, sel_registerName("serviceID")) ? instance : nil;
    }
    int main(void) {
        @autoreleasepool {
            dlopen("/System/Library/PrivateFrameworks/HID.framework/HID", RTLD_NOW);
            void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
            CFTypeRef (*vendor)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, const void *, CFIndex, uint32_t) = dlsym(io, "IOHIDEventCreateVendorDefinedEvent");
            id hinge = service(0xff61, 0x5b);
            if (!vendor || !hinge) { fprintf(stderr, "Duo HID service unavailable\n"); return 1; }
            usleep(300000); // Let backboardd find the new service.
            char *line = NULL; size_t capacity = 0;
            while (getline(&line, &capacity, stdin) > 0) {
                @autoreleasepool {
                    double from, to, milliseconds; char extra;
                    BOOL ok = NO;
                    if (sscanf(line, "sweep %lf %lf %lf %c", &from, &to, &milliseconds, &extra) == 3 &&
                        isfinite(from) && from >= 0 && from <= 180 && isfinite(to) && to >= 0 && to <= 180 &&
                        isfinite(milliseconds) && milliseconds >= 0 && milliseconds <= 1500) {
                        int frames = MAX(1, (int)ceil(milliseconds / 16.667));
                        ok = YES;
                        for (int i = 1; i <= frames && ok; i++) {
                            double progress = (double)i / frames, eased = 1 - pow(1 - progress, 3);
                            NSData *payload = hingePayload(from + (to - from) * eased);
                            CFTypeRef event = vendor(NULL, mach_absolute_time(), 0xff61, 0x5b, 0, payload.bytes, payload.length, 0);
                            ok = event && ((BOOL (*)(id, SEL, id))objc_msgSend)(hinge, sel_registerName("dispatchEvent:"), (__bridge id)event);
                            if (event) CFRelease(event);
                            if (i < frames) usleep((useconds_t)(milliseconds * 1000 / frames));
                        }
                    }
                    puts(ok ? "OK" : "ERROR"); fflush(stdout);
                }
            }
            free(line);
            ((void (*)(id, SEL))objc_msgSend)(hinge, sel_registerName("cancel"));
        }
        return 0;
    }
    """#
}

private extension String {
    /// FNV-1a: the same value on every run, unlike `hashValue`.
    var hashValueStable: UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return hash
    }
}
