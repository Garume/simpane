import Foundation

/// Opens simpane in a new Ghostty split next to the pane it was started from.
enum Split {
    static func open(direction: String, command: [String]) throws {
        guard let code = ["right": "GSrt", "left": "GSlf", "down": "GSdn", "up": "GSup"][direction] else {
            throw Failure("--split must be right, left, down or up")
        }
        let quoted = command.map(quote).joined(separator: " ")
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", ghosttyScript, callerTTY() ?? "", FileManager.default.currentDirectoryPath, code, "/bin/sh -c " + quote(quoted)]
        process.standardOutput = FileHandle.nullDevice; process.standardError = errors
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure("Could not open a split in Ghostty: \(detail.isEmpty ? "no details" : detail)\n" +
                          "Allow your terminal to control Ghostty in System Settings → Privacy & Security → Automation,\nor split the pane yourself and run:\n  \(quoted)")
        }
    }

    static func quote(_ value: String) -> String {
        value.range(of: "^[A-Za-z0-9_./:=@%+-]+$", options: .regularExpression) != nil ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The terminal device of this command or its nearest ancestor that has one. An agent's
    /// shell often has no terminal of its own, but the agent it runs under does.
    private static func callerTTY() -> String? {
        for descriptor in [0, 1, 2] where isatty(Int32(descriptor)) == 1 {
            if let name = ttyname(Int32(descriptor)) { return String(cString: name) }
        }
        var pid = getppid()
        for _ in 0..<16 where pid > 1 {
            guard let output = try? Shell.run("/bin/ps", ["-o", "tty=,ppid=", "-p", String(pid)], timeout: 5) else { return nil }
            let parts = output.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { return nil }
            if !parts[0].hasPrefix("?") { return "/dev/" + parts[0] }
            pid = pid_t(parts[1]) ?? 1
        }
        return nil
    }

    /// Splits the Ghostty terminal on our TTY (or, failing that, the only one in this directory)
    /// with Ghostty 1.3's Apple Events. Taken from terminal-phone (MIT, © 2026 Govijr), which
    /// credits pixel (MIT, Zenbu Labs) for the event and class codes.
    static let ghosttyScript = #"""
    ObjC.import("Foundation");
    function run(argv) {
      const [tty, directory, direction, command] = argv;
      const D = $.NSAppleEventDescriptor;
      const code = (t) => ((t.charCodeAt(0) << 24) | (t.charCodeAt(1) << 16) | (t.charCodeAt(2) << 8) | t.charCodeAt(3)) >>> 0;
      const type = (t) => D.descriptorWithTypeCode(code(t));
      const enumerated = (t) => D.descriptorWithEnumCode(code(t));
      const text = (t) => D.descriptorWithString(t);
      const all = D.descriptorWithDescriptorTypeData(code("abso"), $(" lla").dataUsingEncoding($.NSMacOSRomanStringEncoding));
      function specifier(wanted, from, form, key) {
        const record = D.recordDescriptor;
        record.setDescriptorForKeyword(type(wanted), code("want"));
        record.setDescriptorForKeyword(from, code("from"));
        record.setDescriptorForKeyword(enumerated(form), code("form"));
        record.setDescriptorForKeyword(key, code("seld"));
        return record.coerceToDescriptorType(code("obj "));
      }
      const every = (kind, from) => specifier(kind, from, "indx", all);
      const property = (name, of) => specifier("prop", of, "prop", type(name));
      const ghostty = D.descriptorWithBundleIdentifier("com.mitchellh.ghostty");
      function send(eventClass, eventId, params) {
        const event = D.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(code(eventClass), code(eventId), ghostty, -1, 0);
        for (const key of Object.keys(params)) event.setParamDescriptorForKeyword(params[key], code(key));
        const failure = Ref();
        const reply = event.sendEventWithOptionsTimeoutError(3, 10, failure);
        if (reply.isNil()) throw new Error("Ghostty did not answer.");
        const number = reply.paramDescriptorForKeyword(code("errn"));
        if (!number.isNil()) throw new Error("Ghostty refused the request (" + number.int32Value + ").");
        return reply.paramDescriptorForKeyword(code("----"));
      }
      function flatten(descriptor, out) {
        if (descriptor.isNil()) { out.push(""); return out; }
        if (descriptor.descriptorType === code("list")) {
          for (let i = 1; i <= descriptor.numberOfItems; i++) flatten(descriptor.descriptorAtIndex(i), out);
          return out;
        }
        const value = descriptor.stringValue;
        out.push(value.isNil() ? "" : ObjC.unwrap(value));
        return out;
      }
      const terminals = every("Gtrm", every("Gtab", every("Gwnd", D.nullDescriptor)));
      const read = (name) => { try { return flatten(send("core", "getd", { "----": property(name, terminals) }), []); } catch (e) { return []; } };
      const ids = read("ID  "), ttys = read("Gtty"), directories = read("Gwdr");
      let index = tty ? ttys.indexOf(tty) : -1;
      if (index < 0) {
        const here = directories.map((d, i) => (d === directory ? i : -1)).filter((i) => i >= 0);
        if (here.length === 1) index = here[0];
      }
      if (index < 0 || !ids[index]) throw new Error("Could not find this pane in Ghostty. Run the command from the pane you want to split.");
      const configuration = D.recordDescriptor;
      configuration.setDescriptorForKeyword(text(directory), code("GScD"));
      configuration.setDescriptorForKeyword(text(command), code("GScC"));
      configuration.setDescriptorForKeyword(D.descriptorWithBoolean(false), code("GScW"));
      send("Ghst", "Splt", { "----": specifier("Gtrm", D.nullDescriptor, "ID  ", text(ids[index])), GSpd: enumerated(direction), GSpS: configuration });
      return "ok";
    }
    """#
}
