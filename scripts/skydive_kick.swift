// skydive_kick.swift
// Opens the OpenAI Skydive launcher and hands Skydive one instruction: by default the one that
// sends it to the task queue in ~/Skydive, or with --send any text an agent gives it. Run by
// launchd every 30 minutes when installed with a schedule (install.sh), and by the `skydive`
// command when an agent hands Skydive a task.
//
// It never types system-wide: the launcher is a panel that does not activate Skydive, so typed
// keys would land in the app in front. It presses only the launcher shortcut, at most once per
// run, and only a shortcut that holds Control or Command. Once the launcher window is open it
// writes the instruction into the launcher's text box through the Accessibility API, reads it
// back, and sends Return to Skydive's process alone, only while Skydive reports that box as
// focused. Skydive often leaves a launcher opened by a synthetic shortcut without keyboard focus;
// the default input, auto, then speaks the instruction with `say` for the launcher's microphone.
// --input text never speaks, and --input voice always does. A queue run acts only when the inbox
// has work, the screen is unlocked, the user has been idle, Skydive is running and Skydive shows no
// window.
//
// No run started by the schedule asks macOS to show its Accessibility dialog; only
// --ask-permission does. A standing problem is logged and shown as a notification when it starts
// and at most once a day after that.

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

let usage = """
usage: skydive-kick [options]
  --root DIR          queue folder (default ~/Skydive)
  --now               skip the 3-minute idle test, the minimum gap and the retry limits (manual
                      run); still waits up to 30 s for 10 s without a key press (not with
                      --input voice)
  --min-idle SEC      seconds without keyboard or mouse input before a run (default 180)
  --min-gap SEC       seconds between two runs (default 1500)
  --stale SEC         age after which a task in running/ counts as abandoned (default 3600)
  --max-tries N       runs that handed over the instruction for the same set of tasks before the
                      trigger stops (default 2)
  --input MODE        auto (default): type the instruction when the launcher's text box has
                      keyboard focus, else speak it; text: type only, and hand nothing over
                      when the box lacks focus; voice: speak it with `say` for the microphone
  --prompt TEXT       instruction for a queue run instead of the default
  --send TEXT         hand TEXT to Skydive now, outside the queue; skips the queue, idle, gap and
                      retry checks, and still needs an unlocked screen, a running Skydive, no
                      Skydive window on screen and, as --now, a pause in typing
  --voice NAME        voice for `say` (default Samantha)
  --dry-run           check everything; press, type, say, notify and save nothing
  --probe             open the launcher once, report whether it opened and has a text box, and
                      how long it takes to close by itself (up to 90 s, holding the lock)
  --check-permission  report whether this program may press keys (Accessibility); changes nothing
  --ask-permission    same, and show the macOS prompt that adds it to the Accessibility list

Started by launchd or with `open -n -a "Skydive Kick.app" --args ...`, the program is judged by its
own Accessibility permission. Started from a terminal it borrows the terminal's, so a run from a
terminal says nothing about the schedule.
"""

// MARK: options

let label = "io.github.albert-ying.skydive-bridge"
let skydiveID = "com.openai.sky.dive"
var root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Skydive")
var minIdle = 180.0
var minGap = 1500.0
var stale = 3600.0
var maxTries = 2
let maxAborts = 3  // runs in a row that pressed and handed nothing over before the trigger stops
var now = false
var dryRun = false
var probe = false
var checkPermission = false
var askPermission = false
var promptOverride: String?
var sendText: String?
var inputMode = "auto"
var voice = "Samantha"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(64)
}

var argv = Array(CommandLine.arguments.dropFirst())
func nextArg(_ flag: String) -> String {
    guard !argv.isEmpty else { fail("\(flag) needs a value") }
    return argv.removeFirst()
}
while !argv.isEmpty {
    let a = argv.removeFirst()
    switch a {
    case "--root": root = URL(fileURLWithPath: (nextArg(a) as NSString).expandingTildeInPath)
    case "--now": now = true
    case "--min-idle": minIdle = Double(nextArg(a)) ?? minIdle
    case "--min-gap": minGap = Double(nextArg(a)) ?? minGap
    case "--stale": stale = Double(nextArg(a)) ?? stale
    case "--max-tries": maxTries = Int(nextArg(a)) ?? maxTries
    case "--prompt": promptOverride = nextArg(a)
    case "--send": sendText = nextArg(a)
    case "--input": inputMode = nextArg(a)
    case "--voice": voice = nextArg(a)
    case "--dry-run": dryRun = true
    case "--probe": probe = true
    case "--check-permission": checkPermission = true
    case "--ask-permission": askPermission = true
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown argument \(a)\n\(usage)")
    }
}
if dryRun && (probe || askPermission || sendText != nil) {
    fail("--dry-run cannot be combined with --probe, --send or --ask-permission, which act")
}
if probe && sendText != nil { fail("--probe and --send cannot be combined") }
if !["auto", "text", "voice"].contains(inputMode) { fail("--input must be auto, text or voice") }
if let sendText, sendText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fail("--send needs some text") }

let inbox = root.appendingPathComponent("inbox")
let running = root.appendingPathComponent("running")
let logs = root.appendingPathComponent("logs")
let stateFile = logs.appendingPathComponent("kick_state.json")
let problemsFile = logs.appendingPathComponent("kick_problems.json")
// The typed instruction gives the README's path; the spoken one says it in words a transcriber
// gets right.
let typedPrompt = "Run my Skydive task queue: open \(root.appendingPathComponent("README.md").path) and follow its steps."
let spokenPrompt = "Run my Skydive task queue. Open the README file in the Skydive folder in my home folder, and follow its steps."
let pickupNotice = "Skydive is not taking tasks from the Skydive queue, so the trigger has stopped for now. See \(logs.appendingPathComponent("kick.log").path)."
let permissionNotice = "macOS does not let Skydive Kick press keys, so the Skydive queue is not running. Run scripts/install.sh check in the skydive-bridge folder."

// launchd sets XPC_SERVICE_NAME to the job's label, and LaunchServices to application.<bundle id>.
// A program started from a terminal carries the terminal's name there and borrows its permission.
let ownPermission = (ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? "").contains(label)

// MARK: logging and state

let stamp: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.timeZone = TimeZone.current
    f.formatOptions = [.withInternetDateTime]
    return f
}()

func log(_ message: String) {
    let line = "\(stamp.string(from: Date())) \(message)\n"
    FileHandle.standardOutput.write(line.data(using: .utf8)!)
    do {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let file = logs.appendingPathComponent("kick.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line.data(using: .utf8)!)
    } catch {
        FileHandle.standardError.write("could not write kick.log: \(error)\n".data(using: .utf8)!)
    }
}

struct KickState: Codable {
    var time: Double
    var task: String
    var tries: Int          // runs that handed over the instruction for this set of tasks
    var blockedLogged: Bool?
    var queue: String?      // the set of tasks counted; when it changes, the counts start again
    var aborts: Int?        // runs in a row that pressed and handed nothing over
}

func loadState() -> KickState? {
    guard let data = try? Data(contentsOf: stateFile) else { return nil }
    return try? JSONDecoder().decode(KickState.self, from: data)
}

// The retry limits hold only if the state can be written, so callers check the result.
@discardableResult
func saveState(_ state: KickState) -> Bool {
    do {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
        return loadState() != nil
    } catch {
        log("warning: could not save kick state: \(error)")
        return false
    }
}

// MARK: problems that stop every run

struct Problem: Codable {
    var text: String
    var since: Double
    var alerted: Double
}

// One log line and one notification. The text goes in as an argument, so it cannot act as script.
func alert(_ problem: String) {
    log("blocked: \(problem)")
    let result = run("/usr/bin/osascript", [
        "-e", "on run argv",
        "-e", "display notification (item 1 of argv) with title \"Skydive Kick\"",
        "-e", "end run", problem,
    ])
    if result.status != 0 { log("notification failed: \(result.output)") }
}

// A problem is reported when it starts and at most once a day while it lasts; its end is logged
// once. Nothing is shown when the record cannot be kept, so a broken disk cannot repeat a
// notification every half hour.
func report(_ kind: String, _ problem: String?) {
    var all: [String: Problem] = [:]
    if FileManager.default.fileExists(atPath: problemsFile.path) {
        guard let data = try? Data(contentsOf: problemsFile) else {
            log("warning: \(problemsFile.path) cannot be read; no notification sent")
            return
        }
        all = (try? JSONDecoder().decode([String: Problem].self, from: data)) ?? [:]
    }
    let time = Date().timeIntervalSince1970
    if let problem {
        if let known = all[kind], known.text == problem, time - known.alerted < 86_400 { return }
        all[kind] = Problem(text: problem, since: all[kind]?.since ?? time, alerted: time)
    } else if all.removeValue(forKey: kind) == nil {
        return
    }
    do {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: problemsFile, options: .atomic)
    } catch {
        log("warning: could not save kick problems, so no notification was sent: \(error)")
        return
    }
    if let problem { alert(problem) } else { log("cleared: \(kind) is in order again") }
}

// MARK: checks

// A move keeps a file's modification time, so a task that Skydive just moved into running/ would
// look old and count as abandoned. The newest of the content, attribute-change and
// added-to-folder times says when the task was last touched.
func taskFiles(_ dir: URL) -> [(url: URL, touched: Date)] {
    let keys: [URLResourceKey] = [
        .contentModificationDateKey, .attributeModificationDateKey, .addedToDirectoryDateKey, .isRegularFileKey,
    ]
    guard let items = try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
    else { return [] }
    return items.compactMap { url in
        guard url.pathExtension.lowercased() == "md", !url.lastPathComponent.hasPrefix("_"),
              let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
        else { return nil }
        let dates = [values.contentModificationDate, values.attributeModificationDate, values.addedToDirectoryDate]
        return (url, dates.compactMap { $0 }.max() ?? .distantPast)
    }.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
}

func axTrusted(prompt: Bool) -> Bool {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
}

func screenReady() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    let locked = (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    let onConsole = (d["kCGSSessionOnConsoleKey"] as? Bool) ?? false
    return !locked && onConsole
}

func idleSeconds() -> Double {
    guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
    return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
}

// Seconds since the last key press, the user's or this program's shortcut.
func keyIdleSeconds() -> Double {
    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
}

// A launcher that gets keyboard focus takes the keys typed while it is open into its text box. Runs
// that skip the idle test (--send, --now) still need this long a pause in typing, and wait up to
// 30 seconds for it: the Return that started `skydive ask` in a terminal is itself a key press.
let typingPause = 10.0

func waitForTypingPause() -> Double {
    var typed = keyIdleSeconds()
    guard inputMode != "voice" else { return typed }
    let deadline = Date().addingTimeInterval(30)
    while typed < typingPause && Date() < deadline {
        usleep(250_000)
        typed = keyIdleSeconds()
    }
    return typed
}

// Skydive's visible windows. With Skydive idle and the launcher closed there are none. The
// launcher is a panel above the normal window level, about 509 points wide; while Skydive works it
// may show others, among them a transparent one that covers the display. nil means the window
// list could not be read. Owner and bounds are readable without the Screen Recording permission;
// window titles are not.
struct SkyWindow {
    let layer: Int
    let width: Double
    let height: Double
}

func skydiveWindows() -> [SkyWindow]? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID).map(\.processIdentifier))
    return list.compactMap { w in
        guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
              (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let layer = w[kCGWindowLayer as String] as? Int,
              let bounds = w[kCGWindowBounds as String] as? [String: Any],
              let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double
        else { return nil }
        return SkyWindow(layer: layer, width: width, height: height)
    }
}

func describe(_ windows: [SkyWindow]?) -> String {
    guard let windows else { return "window list unreadable" }
    if windows.isEmpty { return "no Skydive window on screen" }
    return windows.map { "layer \($0.layer) \(Int($0.width))x\(Int($0.height))" }.joined(separator: ", ")
}

func narrowestDisplay() -> Double {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids.prefix(Int(count)).map { Double(CGDisplayBounds($0).width) }.min() ?? .infinity
}

// The launcher: above the normal level, at least 400 points wide and narrower than a display,
// which leaves out the small windows and the one that covers the display.
func launcherOpen() -> Bool {
    let display = narrowestDisplay()
    return (skydiveWindows() ?? []).contains { $0.layer >= 100 && $0.width >= 400 && $0.width < display }
}

func waitFor(_ condition: () -> Bool, seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        usleep(200_000)
    }
    return condition()
}

// MARK: keys and sound

struct Shortcut {
    let key: CGKeyCode
    let flags: CGEventFlags
    let name: String
}

let source = CGEventSource(stateID: .hidSystemState)
var pressedAt: Date?  // when this run last pressed the shortcut

// Skydive stores its launcher shortcut in com.openai.Tinysky (Control-Option-Space when this was
// written). A missing or unreadable entry gives nil, and nothing is pressed: a guessed shortcut
// could reach another app.
func launcherShortcut() -> Shortcut? {
    guard let raw = UserDefaults(suiteName: "com.openai.Tinysky")?.object(forKey: "skydive.launcherShortcut") else {
        return nil
    }
    let data = (raw as? Data) ?? (raw as? String)?.data(using: .utf8)
    guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let keyCode = json["keyCode"] as? Int, let modifiers = json["modifiers"] as? Int,
          (0...127).contains(keyCode), modifiers >= 0
    else { return nil }
    let flags = CGEventFlags(rawValue: UInt64(modifiers) & 0x1E0000)  // shift, control, option, command
    var parts: [String] = []
    if flags.contains(.maskControl) { parts.append("Control") }
    if flags.contains(.maskAlternate) { parts.append("Option") }
    if flags.contains(.maskShift) { parts.append("Shift") }
    if flags.contains(.maskCommand) { parts.append("Command") }
    parts.append("key \(keyCode)")
    return Shortcut(key: CGKeyCode(keyCode), flags: flags, name: parts.joined(separator: "+"))
}

func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
    event.flags = flags
    event.post(tap: .cghidEventTap)
}

// Started with `open` and without -g, this app is brought to the front a moment after launch, and
// would then take keyboard focus from the launcher it opens. It steps back first.
func stepBack() {
    let me = NSRunningApplication.current
    _ = waitFor({ NSWorkspace.shared.frontmostApplication?.processIdentifier == me.processIdentifier }, seconds: 0.6)
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == me.processIdentifier else { return }
    me.hide()
    _ = waitFor({ NSWorkspace.shared.frontmostApplication?.processIdentifier != me.processIdentifier }, seconds: 1.5)
}

// Call stepBack() before the last checks, so the press follows them at once.
func pressShortcut(_ shortcut: Shortcut) {
    let modifierKeys: [(CGEventFlags, CGKeyCode)] = [
        (.maskControl, 59), (.maskAlternate, 58), (.maskShift, 56), (.maskCommand, 55),
    ]
    var held = CGEventFlags()
    for (flag, key) in modifierKeys where shortcut.flags.contains(flag) {
        held.insert(flag)
        post(key, down: true, flags: held)
        usleep(20_000)
    }
    post(shortcut.key, down: true, flags: shortcut.flags)
    usleep(30_000)
    post(shortcut.key, down: false, flags: shortcut.flags)
    for (flag, key) in modifierKeys.reversed() where shortcut.flags.contains(flag) {
        held.remove(flag)
        post(key, down: false, flags: held)
        usleep(20_000)
    }
    pressedAt = Date()
}

// A press is safe only when Skydive is there to take the shortcut, the shortcut cannot type in the
// app in front (Option alone can), and Skydive shows nothing: with a window on screen, a press
// would close a launcher that the user opened or cut into a task that Skydive is working on.
// setupProblem covers the part that stays until someone fixes it.
func setupProblem(_ shortcut: Shortcut?) -> String? {
    guard let shortcut else { return "Skydive's launcher shortcut (com.openai.Tinysky skydive.launcherShortcut) is missing or cannot be read" }
    if NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID).isEmpty {
        return "Skydive is not running"
    }
    if shortcut.flags.isDisjoint(with: [.maskControl, .maskCommand]) {
        return "the launcher shortcut \(shortcut.name) has no Control or Command key and could type"
    }
    return nil
}

func pressProblem(_ shortcut: Shortcut?) -> String? {
    if let problem = setupProblem(shortcut) { return problem }
    guard let windows = skydiveWindows() else { return "the window list cannot be read" }
    if !windows.isEmpty {
        return "Skydive has a window on screen (\(describe(windows))), so the launcher is open or Skydive is working"
    }
    return nil
}

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (-1, "\(error)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func volumeSettings() -> (volume: Int, muted: Bool)? {
    let out = run("/usr/bin/osascript", ["-e", "get volume settings"]).output
    // "output volume:63, input volume:71, alert volume:0, output muted:false"
    var volume: Int?
    var muted: Bool?
    for part in out.split(separator: ",") {
        let kv = part.split(separator: ":").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard kv.count == 2 else { continue }
        if kv[0] == "output volume" { volume = Int(kv[1]) }
        if kv[0] == "output muted" { muted = kv[1] == "true" }
    }
    guard let volume, let muted else { return nil }
    return (volume, muted)
}

func speak(_ text: String) -> Bool {
    // A stop request in the middle of the sentence would leave the volume raised, so it waits for
    // the end (the launchd job allows 20 seconds for this).
    signal(SIGTERM, SIG_IGN)
    defer { signal(SIGTERM, SIG_DFL) }
    let before = volumeSettings()
    // A volume that cannot be read cannot be put back, so it is left alone.
    let quiet = before.map { $0.muted || $0.volume < 50 } ?? false
    if quiet {
        run("/usr/bin/osascript", ["-e", "set volume output volume 60 without output muted"])
    }
    var result = run("/usr/bin/say", ["-v", voice, "-r", "170", text])
    if result.status != 0 {
        result = run("/usr/bin/say", ["-r", "170", text])  // fall back to the system voice
    }
    if quiet, let before {
        run("/usr/bin/osascript", ["-e", "set volume output volume \(before.volume)\(before.muted ? " with output muted" : "")"])
    }
    if result.status != 0 { log("say failed: \(result.output)") }
    return result.status == 0
}

// MARK: the launcher's text box

func axValue(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func axFind(_ element: AXUIElement, depth: Int = 0, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
    if match(element) { return element }
    guard depth < 12 else { return nil }
    for child in axValue(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        if let found = axFind(child, depth: depth + 1, match) { return found }
    }
    return nil
}

func skydiveApp() -> (pid: pid_t, element: AXUIElement)? {
    guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: skydiveID).first?.processIdentifier
    else { return nil }
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, 2)
    return (pid, element)
}

func launcherWindow(_ app: AXUIElement) -> AXUIElement? {
    let windows = axValue(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    return windows.first(where: { axValue($0, kAXTitleAttribute) as? String == "Skydive Launcher" })
}

// The launcher window is titled "Skydive Launcher". Its text box is an editable text area, which
// Skydive 26.1214 labels "Instructions". The box shows only while the launcher's editor is expanded
// (Skydive stores skydive.launcherInput = voiceWithEditor); a collapsed launcher (voice) has an
// "Expand voice input" button instead.
func editableTextArea(_ element: AXUIElement) -> Bool {
    guard axValue(element, kAXRoleAttribute) as? String == kAXTextAreaRole else { return false }
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
        && settable.boolValue
}

// Skydive's focused element comes first: in a freshly opened launcher the box is focused but does not
// always appear among the window's children. The window's tree is searched after that.
func launcherTextBox(_ app: AXUIElement) -> AXUIElement? {
    guard let launcher = launcherWindow(app) else { return nil }
    if let focused = axValue(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
        let element = focused as! AXUIElement
        if editableTextArea(element), let window = axValue(element, kAXWindowAttribute),
           CFEqual(window, launcher) {
            return element
        }
    }
    return axFind(launcher, editableTextArea)
}

func boxText(_ box: AXUIElement) -> String? { axValue(box, kAXValueAttribute) as? String }

func clearBox(_ box: AXUIElement) {
    AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
}

// What stopped a typed handover. canSpeak says the launcher is as it opened, with an empty box and
// nothing submitted, so the instruction may be spoken instead.
struct Miss {
    let problem: String
    let canSpeak: Bool
}

// nil when Skydive took the text, otherwise what went wrong. After a failure the box is empty, unless
// it already held text, which is left as it was.
// No key reaches the app in front: the text is set through Accessibility, and the one Return goes to
// Skydive's process, only while Skydive's focused element is this box.
func typeIntoLauncher(_ text: String) -> Miss? {
    guard let skydive = skydiveApp() else { return Miss(problem: "Skydive is not running", canSpeak: false) }
    var found: AXUIElement?
    _ = waitFor({ found = launcherTextBox(skydive.element); return found != nil }, seconds: 2)
    // A collapsed launcher shows its editor when its expand button is pressed; Skydive then keeps the
    // editor expanded the next time the launcher opens.
    if found == nil, let launcher = launcherWindow(skydive.element),
       let expand = axFind(launcher, { axValue($0, kAXRoleAttribute) as? String == kAXButtonRole
           && axValue($0, kAXDescriptionAttribute) as? String == "Expand voice input" }),
       AXUIElementPerformAction(expand, kAXPressAction as CFString) == .success {
        _ = waitFor({ found = launcherTextBox(skydive.element); return found != nil }, seconds: 3)
    }
    guard let box = found else {
        let mode = UserDefaults(suiteName: skydiveID)?.string(forKey: "skydive.launcherInput") ?? "unknown"
        return Miss(problem: "the launcher has no text box, and none appeared after expanding it (Skydive's launcher input is \(mode))", canSpeak: true)
    }
    // Text already in the box was typed by someone, and is not replaced. An unreadable box is not
    // taken for an empty one.
    guard let current = boxText(box), current.isEmpty else {
        return Miss(problem: "the launcher's text box already holds text, or cannot be read", canSpeak: false)
    }
    guard AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString) == .success,
          waitFor({ boxText(box) == text }, seconds: 1)
    else {
        clearBox(box)
        return Miss(problem: "the launcher's text box did not take the text", canSpeak: true)
    }
    func boxFocused() -> Bool {
        guard let focused = axValue(skydive.element, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(focused, box)
    }
    if !boxFocused() {
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
    // Skydive gives the box keyboard focus when someone opens the launcher, but often not when a
    // synthetic shortcut does, and nothing sent from outside gives it focus later.
    guard waitFor(boxFocused, seconds: 1) else {
        clearBox(box)
        return Miss(problem: "the launcher's text box has no keyboard focus in Skydive", canSpeak: true)
    }
    // Just before Return: the box must still hold exactly this text, and no key may have been pressed
    // since the shortcut, or someone's typing would be submitted with it.
    guard boxText(box) == text else {
        clearBox(box)
        return Miss(problem: "the launcher's text box changed before Return; nothing submitted", canSpeak: false)
    }
    if let pressedAt, keyIdleSeconds() < Date().timeIntervalSince(pressedAt) - 0.1 {
        clearBox(box)
        return Miss(problem: "a key was pressed while the launcher was open; nothing submitted", canSpeak: false)
    }
    // Both events are made before either is posted, so a failure cannot leave half a Return sent.
    guard let returnDown = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
          let returnUp = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else {
        clearBox(box)
        return Miss(problem: "the Return key event could not be made", canSpeak: true)
    }
    for event in [returnDown, returnUp] {
        event.flags = []
        event.postToPid(skydive.pid)
    }
    // Skydive empties the box, replaces the editor, or closes the launcher when it takes the text. A box
    // that still holds the text (with words the microphone added, say) does not count, and neither
    // does a launcher whose Accessibility tree cannot be read.
    func taken() -> Bool {
        if !launcherOpen() { return true }
        guard launcherWindow(skydive.element) != nil else { return false }
        guard let current = launcherTextBox(skydive.element) else { return true }
        guard let value = boxText(current) else { return false }
        return !value.contains(text)
    }
    guard waitFor(taken, seconds: 3) else {
        clearBox(box)
        return Miss(problem: "Skydive did not take the text after Return", canSpeak: false)
    }
    return nil
}

enum Outcome {
    case typed, said
    case failed(String)
}

// Hands the instruction over once the launcher is open. In auto mode a typed handover that left the
// launcher untouched is followed by the spoken one.
func deliver(typed: String, spoken: String) -> Outcome {
    func say() -> Outcome {
        usleep(1_200_000)  // let the microphone start
        guard screenReady() && launcherOpen() else { return .failed("the launcher closed or the screen locked before the sentence") }
        return speak(spoken) ? .said : .failed("say could not speak the sentence")
    }
    if inputMode == "voice" { return say() }
    guard screenReady() && launcherOpen() else { return .failed("the launcher closed or the screen locked before the text") }
    guard let miss = typeIntoLauncher(typed) else { return .typed }
    guard inputMode == "auto", miss.canSpeak else { return .failed(miss.problem) }
    log("\(miss.problem); saying the instruction instead")
    return say()
}

// One run at a time for this user, whatever queue folder it serves: a run started by hand while the
// schedule runs would press a second time and write into the launcher the first one opened.
let lockPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("\(label).lock")

func takeLock() -> Bool {
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
    guard fd >= 0 else { return false }
    return flock(fd, LOCK_EX | LOCK_NB) == 0  // the descriptor stays open until the process ends
}

// MARK: main

if checkPermission || askPermission {
    // Only reports. Clearing a recorded problem is left to the next run, so a check changes nothing.
    let trusted = axTrusted(prompt: askPermission)
    print(trusted ? "Accessibility: allowed" : "Accessibility: not allowed")
    let found = launcherShortcut()
    print("Skydive: \(setupProblem(found) ?? "running, launcher shortcut \(found!.name)")")
    exit(trusted ? 0 : 1)
}

if !dryRun && !takeLock() {
    log("skip: another run of the trigger is in progress, or \(lockPath) cannot be opened")
    // A probe or send asked to press now; the schedule's skip is routine.
    exit(probe || sendText != nil ? 2 : 0)
}

// The permission is checked first and on every run, so that losing it shows at once and not only
// when a task waits and the user is away.
let trusted = axTrusted(prompt: false)
if ownPermission, !dryRun { report("permission", trusted ? nil : permissionNotice) }
if !trusted {
    log(ownPermission ? "blocked: macOS does not let Skydive Kick press keys (Accessibility)"
                      : "blocked: this run was started from a terminal that has no Accessibility permission")
    exit(1)
}

let shortcut = launcherShortcut()

if probe {
    stepBack()
    guard screenReady() else { log("probe: the screen is locked or not on the console; nothing pressed"); exit(2) }
    if let problem = pressProblem(shortcut) { log("probe: \(problem); nothing pressed"); exit(2) }
    pressShortcut(shortcut!)
    let opened = waitFor(launcherOpen, seconds: 8)
    var hasBox = false
    var found = "did not open"
    if opened, let skydive = skydiveApp() {
        hasBox = waitFor({ launcherTextBox(skydive.element) != nil }, seconds: 3)
        found = "opened with a text box"
        if !hasBox {
            // A collapsed launcher counts: a text run presses this button to show the box.
            let expandable = launcherWindow(skydive.element).flatMap { window in
                axFind(window, { axValue($0, kAXRoleAttribute) as? String == kAXButtonRole
                    && axValue($0, kAXDescriptionAttribute) as? String == "Expand voice input" })
            } != nil
            hasBox = expandable
            found = expandable ? "opened collapsed, with its Expand voice input button" : "opened without a text box"
        }
    }
    log("probe: pressed \(shortcut!.name); the launcher \(found) (\(describe(skydiveWindows())))")
    guard opened else { exit(2) }
    // The probe does not try to close the launcher. A second shortcut press toggles it only some of
    // the time, and neither Escape sent to Skydive nor its Stop button closes it (Skydive 26.1214).
    // Left alone it closes by itself (after 54 s in one test), though it can stay open for minutes
    // after someone has used it or while the microphone hears speech.
    let start = Date()
    let closed = waitFor({ skydiveWindows().map { _ in !launcherOpen() } ?? false }, seconds: 90)
    log(closed ? "probe: the launcher closed by itself after \(Int(Date().timeIntervalSince(start))) s"
               : "probe: the launcher was still open after 90 s (\(describe(skydiveWindows())))")
    exit(inputMode != "text" || hasBox ? 0 : 3)
}

if let sendText {
    stepBack()
    let typed = waitForTypingPause()
    if inputMode != "voice" && typed < typingPause {
        log("send: a key was pressed \(Int(typed)) s ago, and the launcher would take the typing; nothing sent")
        exit(2)
    }
    guard screenReady() else { log("send: the screen is locked or not on the console; nothing sent"); exit(2) }
    if let problem = pressProblem(shortcut) { log("send: \(problem); nothing sent"); exit(2) }
    pressShortcut(shortcut!)
    guard waitFor(launcherOpen, seconds: 8) else {
        log("send: the launcher did not open after \(shortcut!.name) (\(describe(skydiveWindows()))); nothing sent")
        exit(2)
    }
    let preview = sendText.replacingOccurrences(of: "\n", with: " ").prefix(80)
    switch deliver(typed: sendText, spoken: sendText) {
    case .failed(let problem): log("send: \(problem); nothing sent"); exit(2)
    case .typed: log("send: typed \(sendText.count) characters for Skydive: \(preview)")
    case .said: log("send: said \(sendText.count) characters for Skydive: \(preview)")
    }
    exit(0)
}

let waiting = taskFiles(inbox)
let inRunning = taskFiles(running)
let abandoned = inRunning.filter { Date().timeIntervalSince($0.touched) >= stale }
let active = inRunning.filter { Date().timeIntervalSince($0.touched) < stale }

if waiting.isEmpty && abandoned.isEmpty {
    if !dryRun {  // the queue has emptied, so Skydive is taking tasks
        report("pickup", nil)
        report("launcher", nil)
    }
    exit(0)  // nothing to do; stay quiet
}
if let current = active.first {
    log("skip: Skydive is working on \(current.url.lastPathComponent)")
    exit(0)
}
let target = (abandoned.first ?? waiting.first)!.url.lastPathComponent
// The counts belong to one set of tasks, folder included: a task that Skydive took into running/
// and left there is a new attempt, not a repeat of the one in inbox/.
let entries = abandoned.map { "running/" + $0.url.lastPathComponent } + waiting.map { "inbox/" + $0.url.lastPathComponent }
let queueEncoder = JSONEncoder()
queueEncoder.outputFormatting = [.withoutEscapingSlashes]
let queue = (try? queueEncoder.encode(entries)).map { String(decoding: $0, as: UTF8.self) } ?? entries.joined(separator: "\n")
let previous = loadState()
if !now, let previous, Date().timeIntervalSince1970 - previous.time < minGap {
    exit(0)  // ran recently
}
let counted = previous?.queue == queue ? previous : nil
let tries = counted?.tries ?? 0
let aborts = counted?.aborts ?? 0
if !now, let counted, tries >= maxTries || aborts >= maxAborts {
    if !dryRun {
        if counted.blockedLogged != true {
            let why = tries >= maxTries
                ? "Skydive has not finished \(target) after \(tries) runs that handed over the instruction"
                : "\(aborts) runs in a row pressed the shortcut and handed nothing over"
            log("gave up: \(why). The trigger waits for the inbox to change or for a run with --now.")
            var updated = counted
            updated.blockedLogged = true
            saveState(updated)
        }
        report("pickup", pickupNotice)  // shown when the problem starts and at most once a day
    }
    exit(0)
}
guard screenReady() else {
    log("skip: screen locked or session not on console (\(waiting.count) waiting)")
    exit(0)
}
let idle = idleSeconds()
if !now && idle < minIdle {
    log("skip: the user was active \(Int(idle)) s ago (\(waiting.count) waiting)")
    exit(0)
}
let typed = now ? waitForTypingPause() : keyIdleSeconds()
if now && inputMode != "voice" && typed < typingPause {
    log("skip: a key was pressed \(Int(typed)) s ago, and the launcher would take the typing (\(waiting.count) waiting)")
    exit(0)
}
if let problem = pressProblem(shortcut) {
    log("skip: \(problem); nothing pressed (\(waiting.count) waiting)")
    // After this trigger has pressed for the same tasks, a launcher that stays open makes every
    // later run skip, so it is reported (whoever opened it).
    if !dryRun, let counted, counted.tries > 0 || (counted.aborts ?? 0) > 0, launcherOpen() {
        report("launcher", "The Skydive launcher stays open while a task waits in the Skydive queue, so the trigger skips. Close the launcher, or start the task from it yourself.")
    }
    exit(0)
}
if !dryRun { report("launcher", nil) }

let queueTyped = promptOverride ?? typedPrompt
let queueSpoken = promptOverride ?? spokenPrompt
if dryRun {
    let how = ["auto": "type \"\(queueTyped)\" (or say \"\(queueSpoken)\" if the box lacks focus)",
               "text": "type \"\(queueTyped)\"", "voice": "say \"\(queueSpoken)\""][inputMode]!
    log("dry run: would press \(shortcut!.name) and \(how) (\(waiting.count) waiting, \(abandoned.count) abandoned)")
    exit(0)
}

// Count the run before pressing, both as a try and as a run that handed nothing over, so a run
// that is stopped or cannot save its result still counts toward both limits. The outcome then
// gives back the count that did not happen.
@discardableResult
func record(tries: Int, aborts: Int) -> Bool {
    saveState(KickState(time: Date().timeIntervalSince1970, task: target, tries: tries,
                        blockedLogged: false, queue: queue, aborts: aborts))
}
func noSend(_ why: String) -> Never {
    record(tries: tries, aborts: aborts + 1)
    log("abort: \(why); nothing handed over; \(aborts + 1) in a row")
    exit(2)
}
guard record(tries: tries + 1, aborts: aborts + 1) else {
    log("skip: \(stateFile.path) cannot be saved, so the retry limits would not hold; nothing pressed")
    exit(1)
}
// The checks above ran before the write; the screen, Skydive or the keyboard may have changed since.
stepBack()
if !screenReady() || pressProblem(shortcut) != nil || (now && inputMode != "voice" && keyIdleSeconds() < typingPause)
    || taskFiles(running).contains(where: { Date().timeIntervalSince($0.touched) < stale }) {
    if let previous { saveState(previous) } else { try? FileManager.default.removeItem(at: stateFile) }
    log("skip: the screen locked, Skydive showed a window or took a task into running/, or a key was pressed just before the press; nothing pressed")
    exit(0)
}
pressShortcut(shortcut!)
guard waitFor(launcherOpen, seconds: 8) else {
    noSend("the launcher did not open after \(shortcut!.name) (\(describe(skydiveWindows())))")
}
let how: String
switch deliver(typed: queueTyped, spoken: queueSpoken) {
case .failed(let problem): noSend(problem)
case .typed: how = "typed"
case .said: how = "said"
}

record(tries: tries + 1, aborts: 0)
log("kicked: \(how) the queue instruction; \(waiting.count) waiting, \(abandoned.count) abandoned; first \(target); try \(tries + 1)")
