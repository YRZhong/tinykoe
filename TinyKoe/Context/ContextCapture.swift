import AppKit
import ApplicationServices
import Foundation
import TinyKoeKit

enum ContextCapture {
    private static let maxTokenBudget = 800
    private static let maxBeforeChars = 300
    private static let maxAfterChars = 100
    private static let maxWindowNodes = 120
    private static let maxWindowDepth = 6

    /// Electron apps only build their accessibility tree once a client sets
    /// `AXManualAccessibility`, and they build it asynchronously, so the first
    /// read right after setting it usually comes back empty. Apps are detected
    /// by the bundled Electron framework (bundle-id guessing misfires), and
    /// the flag is also set as soon as such an app is activated, so the tree
    /// is ready by the time the user starts dictating.
    private static let electronLock = NSLock()
    private static var electronCache: [String: Bool] = [:]
    private static var activationObserver: NSObjectProtocol?

    static func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        electronLock.lock()
        if let cached = electronCache[url.path] {
            electronLock.unlock()
            return cached
        }
        electronLock.unlock()
        let framework = url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        let result = FileManager.default.fileExists(atPath: framework.path)
        electronLock.lock()
        electronCache[url.path] = result
        electronLock.unlock()
        return result
    }

    private static func enableManualAccessibility(pid: pid_t) {
        AXUIElementSetAttributeValue(
            AXUIElementCreateApplication(pid),
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )
    }

    /// Call once at launch.
    static func startPreparingElectronApps() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let settings = Settings.shared
            guard settings.engine.supportsContext, settings.sendWindowContext,
                  Permissions.accessibilityGranted,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  isElectron(app)
            else { return }
            let pid = app.processIdentifier
            DispatchQueue.global(qos: .utility).async {
                _ = configureAXTimeout
                enableManualAccessibility(pid: pid)
            }
        }
    }

    /// Budget for reading text via Accessibility. Screenshots get their own,
    /// longer budget and never hold the text back.
    private static let textTimeout: TimeInterval = 0.15
    private static let screenshotTimeout: TimeInterval = 0.6
    /// Per-call cap for AX IPC, so a hung target app cannot stall capture
    /// (the system default is ~6 s per call).
    private static let axMessagingTimeout: Float = 0.08

    private static let configureAXTimeout: Void = {
        // Setting it on the system-wide element makes it the global default
        // for every AX element this process creates.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), axMessagingTimeout)
    }()

    static func capture(
        frontmostApp: NSRunningApplication?,
        hotwords: [String],
        includeWindowContext: Bool,
        includeScreenshot: Bool
    ) async -> CaptureContext {
        let fitted = TokenEstimate.fitHotwords(hotwords)
        if fitted.dropped > 0 {
            Log.context.info("Hotwords over the \(TokenEstimate.hotwordBudget)-token limit; dropped \(fitted.dropped)")
        }
        var result = CaptureContext(hotwords: fitted.kept)
        guard includeWindowContext, let app = frontmostApp else {
            return result
        }

        let pid = app.processIdentifier
        let appName = app.localizedName ?? ""
        let electron = isElectron(app)

        async let texts: [String]? = firstResult(within: textTimeout) {
            let deadline = Date().addingTimeInterval(textTimeout)
            return captureAccessibilityText(pid: pid, appName: appName, isElectron: electron, deadline: deadline)
        }
        async let shot: String?? = includeScreenshot
            ? firstResult(within: screenshotTimeout) { await WindowScreenshot.captureActiveWindow(pid: pid) }
            : nil

        result.texts = await texts ?? []
        result.imageDataURL = (await shot) ?? nil
        if result.texts.isEmpty {
            Log.context.debug("No window text captured within budget")
        }
        return result
    }

    /// Runs `operation` detached and returns its value, or `nil` once
    /// `seconds` elapse — whichever comes first. Unlike a task group, this
    /// does not wait for a slow operation to finish (AX calls and
    /// ScreenCaptureKit ignore cancellation); the straggler just finishes in
    /// the background and its result is dropped.
    private static func firstResult<T>(
        within seconds: TimeInterval,
        _ operation: @escaping () async -> T
    ) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let gate = ResumeOnce(continuation)
            Task.detached(priority: .userInitiated) {
                gate.resume(await operation())
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                gate.resume(nil)
            }
        }
    }

    private static func captureAccessibilityText(
        pid: pid_t,
        appName: String,
        isElectron: Bool,
        deadline: Date
    ) -> [String] {
        guard Permissions.accessibilityGranted else { return [] }
        _ = configureAXTimeout

        let appElement = AXUIElementCreateApplication(pid)
        if isElectron {
            // Usually already set on activation; harmless to repeat.
            enableManualAccessibility(pid: pid)
        }

        var items: [String] = []
        var windowTitle = ""

        if let win = copyElement(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
            windowTitle = copyString(win, attribute: kAXTitleAttribute as CFString) ?? ""
        }

        var gotFocusedText = false
        if let focused = copyElement(appElement, attribute: kAXFocusedUIElementAttribute as CFString) {
            if isSecureField(focused) {
                // Never read anything while a password field is focused.
                return []
            }
            if let value = copyString(focused, attribute: kAXValueAttribute as CFString),
               !value.isEmpty {
                let ns = value as NSString
                if let range = copySelectedRange(focused),
                   range.location >= 0,
                   range.location <= ns.length {
                    let beforeStart = max(0, range.location - maxBeforeChars)
                    let before = ns.substring(with: NSRange(location: beforeStart, length: range.location - beforeStart))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let selLen = min(range.length, ns.length - range.location)
                    let selected = selLen > 0
                        ? ns.substring(with: NSRange(location: range.location, length: selLen))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        : ""
                    let afterStart = min(ns.length, range.location + selLen)
                    let afterLen = min(maxAfterChars, ns.length - afterStart)
                    let after = afterLen > 0
                        ? ns.substring(with: NSRange(location: afterStart, length: afterLen))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        : ""

                    // Ordered newest-to-oldest
                    if !before.isEmpty { items.append(before) }
                    if !selected.isEmpty { items.append(selected) }
                    if !after.isEmpty { items.append(after) }
                    gotFocusedText = !items.isEmpty
                } else {
                    let tail = String(value.suffix(maxBeforeChars))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty {
                        items.append(tail)
                        gotFocusedText = true
                    }
                }
            }
        }

        if !gotFocusedText,
           let win = copyElement(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
            let visible = collectVisibleText(root: win, deadline: deadline)
            if !visible.isEmpty {
                items.append(visible)
            }
        }

        if !appName.isEmpty || !windowTitle.isEmpty {
            let header = [appName, windowTitle].filter { !$0.isEmpty }.joined(separator: " — ")
            items.append(header)
        }

        return trimToTokenBudget(items, budget: maxTokenBudget)
    }

    /// Password fields have role `AXTextField` and subrole
    /// `AXSecureTextField`; check both to be safe.
    private static func isSecureField(_ element: AXUIElement) -> Bool {
        let secure = kAXSecureTextFieldSubrole as String
        return copyString(element, attribute: kAXSubroleAttribute as CFString) == secure
            || copyString(element, attribute: kAXRoleAttribute as CFString) == secure
    }

    private static func collectVisibleText(root: AXUIElement, deadline: Date) -> String {
        var chunks: [String] = []
        var visited = 0

        func walk(_ el: AXUIElement, depth: Int) {
            guard depth <= maxWindowDepth, visited < maxWindowNodes, Date() < deadline else { return }
            visited += 1

            if isSecureField(el) { return }
            let role = copyString(el, attribute: kAXRoleAttribute as CFString) ?? ""

            if role == "AXStaticText" || role == "AXTextField" || role == "AXTextArea" {
                if let val = copyString(el, attribute: kAXValueAttribute as CFString) {
                    let t = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && t.count <= 200 {
                        chunks.append(t)
                    }
                }
            }

            if let children = copyChildren(el) {
                for child in children {
                    if visited >= maxWindowNodes { break }
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return chunks.joined(separator: "\n")
    }

    private static func estimateTokens(_ text: String) -> Int {
        TokenEstimate.count(text)
    }

    private static func trimToTokenBudget(_ items: [String], budget: Int) -> [String] {
        var result: [String] = []
        var used = 0
        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let cost = estimateTokens(trimmed)
            if used + cost <= budget {
                result.append(trimmed)
                used += cost
            } else {
                let remaining = budget - used
                if remaining > 16 {
                    let approxChars = max(remaining, 16)
                    result.append(String(trimmed.prefix(approxChars)))
                }
                break
            }
        }
        return result
    }

    private static func copyElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXUIElementGetTypeID()
        else { return nil }
        return (ref as! AXUIElement)
    }

    private static func copyString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let str = value as? String
        else { return nil }
        return str
    }

    private static func copySelectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func copyChildren(_ element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement]
        else { return nil }
        return arr
    }
}

/// Resumes a continuation exactly once, from whichever caller gets there first.
private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?

    init(_ continuation: CheckedContinuation<T?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T?) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
