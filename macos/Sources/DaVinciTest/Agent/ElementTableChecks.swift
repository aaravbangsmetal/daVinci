import AppKit
import ApplicationServices
@testable import DaVinciKit
import Foundation

/// P21.2: the Accessibility element table, its row format, its secure-field
/// exclusion, the stale-target check and the press, focus and type actions.
@MainActor
enum ElementTableChecks {
    static func run(_ check: (String, Bool) -> Void) {
        readerChecks(check)
        rowChecks(check)
        secureChecks(check)
        limitChecks(check)
        actionChecks(check)
        stepExecutorChecks(check)
        asyncChecks(check)
        fixtureChecks(check)
    }

    // MARK: - Fixture window

    private static func fixtureChecks(_ check: (String, Bool) -> Void) {
        let app = NSApplication.shared
        if !app.isRunning {
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
        }
        let fixture = MacElementFixtureWindow()
        fixture.show()
        fixture.showSheet()
        defer { fixture.close() }
        check(
            "elements: the fixture window has fields, a button, a sheet and a secure field",
            !(fixture.nameField.cell is NSSecureTextFieldCell)
                && fixture.secureField.cell is NSSecureTextFieldCell
                && fixture.sendButton.title == "Send"
                && fixture.sheetButton.title == "Confirm"
                && fixture.secureField.stringValue == "fixture-secret-value"
        )
        fixture.sendButton.performClick(nil)
        check(
            "elements: the fixture button acts and its sheet opens",
            fixture.sendCount == 1 && fixture.window.attachedSheet === fixture.sheet
        )

        guard AXIsProcessTrusted() else {
            print("SKIP elements: live Accessibility read of the fixture window (Accessibility not granted to the test process)")
            fixture.dismissSheet()
            return
        }

        // The AX request to our own process is answered by the main thread, so
        // it runs on a background thread while the main run loop keeps turning.
        var result: (elements: [MacElement], rows: [String])?
        final class Box: @unchecked Sendable { var value: (elements: [MacElement], rows: [String])? }
        let box = Box()
        Thread.detachNewThread {
            let backend = SystemAXBackend()
            if let application = backend.application(pid: getpid()) {
                let elements = MacElementReader.elements(in: application)
                let rows = MacElementRow.lines(for: elements, mapping: .identity(size: CGSize(width: 1440, height: 900)))
                box.value = (elements, rows)
            }
        }
        let deadline = Date().addingTimeInterval(5)
        while box.value == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        result = box.value
        fixture.dismissSheet()

        guard let result else {
            check("elements: live Accessibility read of the fixture window", false)
            return
        }
        let rows = result.rows.joined(separator: "\n")
        check(
            "elements: the live AX tree lists the fixture's button and sheet",
            rows.contains("button \"Send\"") && rows.contains("button \"Confirm\"")
        )
        check(
            "elements: the live AX tree tags elements in an open sheet",
            rows.contains("(in open sheet)")
        )
        check(
            "elements: the live AX tree never exposes the secure field or its value",
            !rows.contains("fixture-secret-value")
                && !rows.contains("Password")
                && !rows.contains("password-field")
                && !result.elements.contains(where: { $0.value == "fixture-secret-value" })
        )
    }

    // MARK: - Fixtures

    private final class FakeNode: MacAXNode, @unchecked Sendable {
        var attributes: [String: Any]
        var children: [FakeNode]
        var performed: [String] = []
        var setValues: [String: Any] = [:]
        var valueReadCount = 0
        var acceptsSelectedText = true
        var acceptsValue = true

        init(
            role: String,
            subrole: String? = nil,
            title: String? = nil,
            value: String? = nil,
            frame: CGRect = .zero,
            enabled: Bool = true,
            actions: [String] = [],
            children: [FakeNode] = []
        ) {
            var attributes: [String: Any] = [kAXRoleAttribute: role]
            if let subrole { attributes[kAXSubroleAttribute] = subrole }
            if let title { attributes[kAXTitleAttribute] = title }
            if let value { attributes[kAXValueAttribute] = value }
            if !actions.isEmpty { attributes["AXActionNames"] = actions }
            attributes[kAXEnabledAttribute] = enabled
            var rect = frame
            if let axFrame = AXValueCreate(.cgRect, &rect) {
                attributes["AXFrame"] = axFrame
            }
            self.attributes = attributes
            self.children = children
        }

        func axValue(_ attribute: String) -> Any? {
            if attribute == kAXValueAttribute { valueReadCount += 1 }
            return attributes[attribute]
        }

        func axSet(_ attribute: String, _ value: Any) -> Bool {
            switch attribute {
            case kAXFocusedAttribute:
                setValues[attribute] = value
                return true
            case kAXSelectedTextAttribute:
                guard acceptsSelectedText else { return false }
                setValues[attribute] = value
                let old = attributes[kAXValueAttribute] as? String ?? ""
                attributes[kAXValueAttribute] = old + (value as? String ?? "")
                return true
            case kAXValueAttribute:
                guard acceptsValue else { return false }
                setValues[attribute] = value
                attributes[kAXValueAttribute] = value
                return true
            default:
                return false
            }
        }

        func axPerform(_ action: String) -> Bool {
            performed.append(action)
            return action == kAXPressAction
        }

        func axChildren() -> [MacAXNode] { children }

        func axIsSame(_ other: MacAXNode) -> Bool { (other as AnyObject) === self }

        var axIdentity: Int { ObjectIdentifier(self).hashValue }
    }

    private final class FakeBackend: MacAXBackend, @unchecked Sendable {
        var application: MacAXApplication?
        var posted: [(text: String, pid: pid_t)] = []
        var postResult = true

        func application(pid: pid_t) -> MacAXApplication? { application }

        func postText(_ text: String, to pid: pid_t) async -> Bool {
            posted.append((text, pid))
            return postResult
        }
    }

    private static func application(
        focused: FakeNode?,
        windows: [FakeNode] = [],
        menuBar: FakeNode? = nil
    ) -> MacAXApplication {
        MacAXApplication(
            focusedWindow: { focused },
            windows: { windows },
            menuBar: { menuBar }
        )
    }

    // MARK: - Reader

    private static func readerChecks(_ check: (String, Bool) -> Void) {
        let sendButton = FakeNode(
            role: "AXButton",
            title: "Send",
            frame: CGRect(x: 10, y: 20, width: 80, height: 30),
            actions: [kAXPressAction]
        )
        let sheet = FakeNode(role: "AXSheet", children: [sendButton])
        let focused = FakeNode(role: "AXWindow", title: "Compose", children: [sheet])
        let otherButton = FakeNode(role: "AXButton", title: "Other", frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        let otherWindow = FakeNode(role: "AXWindow", children: [otherButton])
        let menuItem = FakeNode(role: "AXMenuItem", title: "Save", frame: CGRect(x: 0, y: 0, width: 100, height: 16))
        let menu = FakeNode(role: "AXMenu", children: [menuItem])
        let menuBar = FakeNode(role: "AXMenuBar", children: [menu])
        let app = application(focused: focused, windows: [focused, otherWindow], menuBar: menuBar)
        let elements = MacElementReader.elements(in: app)
        let roles = elements.map(\.role)
        let names = elements.map(\.name)
        check(
            "elements: focused window is read first, then other windows, then menus",
            names == ["Send", "Other", "Save"] && roles == ["button", "button", "menu item"]
        )
        check(
            "elements: sheet and menu context are tagged",
            elements.first?.context == .sheet && elements.last?.context == .menu
        )
        check(
            "elements: numbers are consecutive from 1",
            elements.map(\.number) == Array(1...elements.count)
        )

        let textField = FakeNode(
            role: "AXTextField",
            title: "To",
            value: "ada@example.com",
            frame: CGRect(x: 10, y: 10, width: 200, height: 24)
        )
        let nearLabel = FakeNode(role: "AXStaticText", title: "To", frame: CGRect(x: 260, y: 12, width: 40, height: 18))
        let farLabel = FakeNode(role: "AXStaticText", title: "Footer", frame: CGRect(x: 900, y: 600, width: 60, height: 18))
        let unknown = FakeNode(role: "AXGroup", title: "Group")
        let window = FakeNode(role: "AXWindow", children: [textField, nearLabel, farLabel, unknown])
        let filtered = MacElementReader.elements(in: application(focused: window))
        check(
            "elements: only actionable roles and static text near a field are kept",
            filtered.map(\.name) == ["To", "To"]
                && filtered.map(\.role) == ["text field", "static text"]
        )
        check(
            "elements: a field carries its value",
            filtered.first?.value == "ada@example.com"
        )
    }

    // MARK: - Row format

    private static func rowChecks(_ check: (String, Bool) -> Void) {
        let button = FakeNode(
            role: "AXButton",
            title: "Send",
            frame: CGRect(x: 10, y: 20, width: 80, height: 30)
        )
        let sheet = FakeNode(role: "AXSheet", children: [button])
        let window = FakeNode(role: "AXWindow", children: [sheet])
        let elements = MacElementReader.elements(in: application(focused: window))
        let row = elements.first.map {
            MacElementRow.text(for: $0, mapping: .identity(size: CGSize(width: 1000, height: 1000)))
        }
        check(
            "elements: row format is #N role \"name\" @x,y,w,h (in open sheet)",
            row == "#1 button \"Send\" @10,20,80,30 (in open sheet)"
        )

        let mapping = MacFrameMapping(
            frameSize: CGSize(width: 640, height: 320),
            contentRect: CGRect(x: 0, y: 0, width: 1280, height: 640)
        )
        let mapped = elements.first.map { MacElementRow.text(for: $0, mapping: mapping) }
        check(
            "elements: row coordinates are in frame pixels through the turn's mapping",
            mapped == "#1 button \"Send\" @5,10,40,15 (in open sheet)"
        )

        let quoted = MacElement(
            number: 4,
            role: "button",
            axRole: "AXButton",
            name: "Say \"hi\"",
            value: nil,
            frame: CGRect(x: 0, y: 0, width: 10, height: 10),
            enabled: true,
            context: .window
        )
        check(
            "elements: quotes in a name are escaped",
            MacElementRow.text(for: quoted, mapping: .identity(size: CGSize(width: 100, height: 100)))
                == "#4 button \"Say \\\"hi\\\"\" @0,0,10,10"
        )
    }

    // MARK: - Secure fields

    private static func secureChecks(_ check: (String, Bool) -> Void) {
        let secret = "hunter2-correct-horse"
        let secureChild = FakeNode(role: "AXButton", title: "Reveal")
        let secure = FakeNode(
            role: "AXTextField",
            subrole: "AXSecureTextField",
            title: "Password",
            value: secret,
            frame: CGRect(x: 10, y: 10, width: 200, height: 24),
            children: [secureChild]
        )
        let plain = FakeNode(
            role: "AXTextField",
            title: "Email",
            value: "ada@example.com",
            frame: CGRect(x: 10, y: 50, width: 200, height: 24)
        )
        let window = FakeNode(role: "AXWindow", children: [secure, plain])
        let elements = MacElementReader.elements(in: application(focused: window))
        let rows = MacElementRow.lines(for: elements, mapping: .identity(size: CGSize(width: 500, height: 500)))
        let combined = rows.joined(separator: "\n")
        check(
            "elements: a secure field and its subtree are never listed",
            !combined.contains(secret)
                && !combined.contains("Password")
                && !combined.contains("Reveal")
                && elements.map(\.name) == ["Email"]
        )
        check(
            "elements: the secure field's value attribute is never read",
            secure.valueReadCount == 0 && secureChild.valueReadCount == 0
        )
    }

    // MARK: - Limits

    private static func limitChecks(_ check: (String, Bool) -> Void) {
        var chain = FakeNode(role: "AXButton", title: "Leaf", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        for level in stride(from: 12, through: 0, by: -1) {
            chain = FakeNode(role: "AXGroup", title: "Level \(level)", children: [chain])
        }
        let deep = MacElementReader.elements(in: application(focused: chain))
        check(
            "elements: a node at depth 13 (1-based 14) is not read",
            deep.isEmpty
        )

        var twelve = FakeNode(role: "AXButton", title: "Leaf", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        for _ in 0..<12 {
            twelve = FakeNode(role: "AXGroup", children: [twelve])
        }
        let atLimit = MacElementReader.elements(in: application(focused: twelve))
        check(
            "elements: a node at depth 12 is read",
            atLimit.map(\.name) == ["Leaf"]
        )

        let many = (0..<350).map { index in
            FakeNode(role: "AXButton", title: "B\(index)", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let window = FakeNode(role: "AXWindow", children: many)
        let capped = MacElementReader.elements(in: application(focused: window))
        check(
            "elements: the table is capped at 300 elements",
            capped.count == 300
        )
    }

    // MARK: - Actions

    private static func actionChecks(_ check: (String, Bool) -> Void) {
        let button = FakeNode(
            role: "AXButton",
            title: "Send",
            frame: CGRect(x: 10, y: 20, width: 80, height: 30),
            actions: [kAXPressAction]
        )
        let field = FakeNode(
            role: "AXTextField",
            title: "Name",
            value: "",
            frame: CGRect(x: 10, y: 60, width: 200, height: 24)
        )
        let window = FakeNode(role: "AXWindow", children: [button, field])
        let backend = FakeBackend()
        backend.application = application(focused: window)
        let service = MacElementTableService(backend: backend)

        let semaphore = DispatchSemaphore(value: 0)
        var pressResult: MacActionResult?
        var staleResult: MacActionResult?
        var focusResult: MacActionResult?
        var typeResult: MacActionResult?
        var fallbackResult: MacActionResult?
        var postedAfterType: Int?
        var snapshotted: [MacElement] = []
        var protocolElements: [Element] = []
        Task {
            _ = try? await service.snapshotElements(pid: 42)
            protocolElements = (try? await (service as any ElementTable).snapshot(pid: 42)) ?? []
            pressResult = await service.press(number: 1, pid: 42)
            focusResult = await service.focus(number: 2, pid: 42)
            typeResult = await service.type(number: 2, text: "Ada", pid: 42)
            postedAfterType = backend.posted.count
            snapshotted = await service.cachedSnapshot(pid: 42)
            // Move the button 20 pt: the next press must refuse it.
            var moved = CGRect(x: 30, y: 20, width: 80, height: 30)
            button.attributes["AXFrame"] = AXValueCreate(.cgRect, &moved)
            staleResult = await service.press(number: 1, pid: 42)

            // A field that refuses both AX writes falls back to key events.
            let stubborn = FakeNode(
                role: "AXTextField",
                title: "Stubborn",
                value: "",
                frame: CGRect(x: 10, y: 100, width: 200, height: 24)
            )
            stubborn.acceptsSelectedText = false
            stubborn.acceptsValue = false
            let stubbornWindow = FakeNode(role: "AXWindow", children: [stubborn])
            backend.application = application(focused: stubbornWindow)
            _ = try? await service.snapshotElements(pid: 43)
            fallbackResult = await service.type(number: 1, text: "hello", pid: 43)
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }

        check(
            "elements: press performs AXPress on the element",
            pressResult == .ok && button.performed == [kAXPressAction]
        )
        check(
            "elements: focus sets the focused attribute",
            focusResult == .ok
                && (field.setValues[kAXFocusedAttribute] as? Bool) == true
        )
        check(
            "elements: type sets the value and verifies it",
            typeResult == .ok
                && (field.attributes[kAXValueAttribute] as? String) == "Ada"
                && postedAfterType == 0
        )
        check(
            "elements: a moved element returns stale_target before acting",
            staleResult?.code == "stale_target" && staleResult?.ok == false
                && button.performed.count == 1
        )
        check(
            "elements: an out-of-range element is not found",
            {
                let result = expectation(timeout: 5) { done in
                    Task { done(await service.press(number: 99, pid: 42)) }
                }
                return result?.code == "not_found"
            }()
        )
        check(
            "elements: type falls back to background key events when the value does not change",
            fallbackResult?.ok == true
                && fallbackResult?.code == "key_events"
                && backend.posted.count == 1
                && backend.posted.first?.text == "hello"
                && backend.posted.first?.pid == 43
        )
        check(
            "elements: the cached snapshot keeps the table that was shown",
            snapshotted.contains(where: { $0.name == "Send" })
        )
        check(
            "elements: conforms to ElementTable and maps index, role, name and frame",
            protocolElements.contains {
                $0.index == 1 && $0.role == "button" && $0.name == "Send"
                    && $0.frame == CGRect(x: 10, y: 20, width: 80, height: 30)
            }
        )
    }

    // MARK: - Step executor

    private final class RecordingSink: MacEventSink, @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(event: CGEvent, pid: pid_t?)] = []

        func post(_ event: CGEvent, to pid: pid_t?) {
            lock.lock()
            items.append((event, pid))
            lock.unlock()
        }

        var posted: [(event: CGEvent, pid: pid_t?)] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private static func stepExecutorChecks(_ check: (String, Bool) -> Void) {
        let button = FakeNode(
            role: "AXButton",
            title: "Send",
            frame: CGRect(x: 10, y: 20, width: 80, height: 30),
            actions: [kAXPressAction]
        )
        let field = FakeNode(
            role: "AXTextField",
            title: "Name",
            value: "",
            frame: CGRect(x: 10, y: 60, width: 200, height: 24)
        )
        let window = FakeNode(role: "AXWindow", children: [button, field])
        let backend = FakeBackend()
        backend.application = application(focused: window)
        let service = MacElementTableService(backend: backend)
        let sink = RecordingSink()
        let layout = MacKeyboardLayout(
            unmodified: ["a": .init(keyCode: 0, needsShift: false)],
            shifted: [:]
        )
        let poster = MacEventPoster(sink: sink, layout: { layout })
        let executor = MacStepExecutor(pid: 42, mode: .background, table: service, poster: poster)
        let mapping = FrameMapping(origin: CGPoint(x: 10, y: 20), scale: 2)

        let semaphore = DispatchSemaphore(value: 0)
        var results: [String: StepOutcome] = [:]
        var clickPoint: CGPoint?
        var clickPid: pid_t?
        var keyFlags: CGEventFlags?
        var heldAfterHold = 0
        var heldAfterRelease = 0
        var stopOutcome: StepOutcome?
        var stopElapsed: TimeInterval = 1

        Task {
            _ = try? await service.snapshotElements(pid: 42)
            results["press"] = await executor.run(.press(element: 1), mapping: mapping)
            results["focus"] = await executor.run(.focus(element: 2), mapping: mapping)
            results["type"] = await executor.run(.typeInto(element: 2, text: "Ada"), mapping: mapping)
            results["click"] = await executor.run(.click(CGPoint(x: 100, y: 60)), mapping: mapping)
            if let item = sink.posted.last {
                clickPoint = item.event.location
                clickPid = item.pid
            }
            results["key"] = await executor.run(.key("cmd+a"), mapping: mapping)
            keyFlags = sink.posted.last?.event.flags
            results["move"] = await executor.run(.movePointer(CGPoint(x: 10, y: 10)), mapping: mapping)

            var moved = CGRect(x: 40, y: 20, width: 80, height: 30)
            button.attributes["AXFrame"] = AXValueCreate(.cgRect, &moved)
            results["stale"] = await executor.run(.press(element: 1), mapping: mapping)

            executor.configure(pid: 42, mode: .drive)
            results["hold"] = await executor.run(.holdMouse, mapping: mapping)
            heldAfterHold = poster.heldMouseCount
            executor.releaseAll()
            heldAfterRelease = poster.heldMouseCount
            results["release"] = await executor.run(.releaseMouse, mapping: mapping)

            let waiter = Task {
                await executor.run(.wait(milliseconds: 500), mapping: mapping)
            }
            try? await Task.sleep(for: .milliseconds(20))
            let start = ProcessInfo.processInfo.systemUptime
            MacStopCenter.shared.trip()
            stopOutcome = await waiter.value
            stopElapsed = ProcessInfo.processInfo.systemUptime - start
            executor.configure(pid: nil, mode: .background)
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }

        check(
            "steps: StepExecutor runs press, focus and type through the table",
            results["press"] == StepOutcome(status: .ok)
                && results["focus"] == StepOutcome(status: .ok)
                && results["type"] == StepOutcome(status: .ok)
                && (field.attributes[kAXValueAttribute] as? String) == "Ada"
        )
        check(
            "steps: StepExecutor maps frame points through FrameMapping and posts to the pid",
            results["click"] == StepOutcome(status: .ok)
                && abs((clickPoint?.x ?? 0) - 60) < 0.6
                && abs((clickPoint?.y ?? 0) - 50) < 0.6
                && clickPid == 42
        )
        check(
            "steps: StepExecutor posts chords with layout key codes",
            results["key"] == StepOutcome(status: .ok)
                && keyFlags?.contains(.maskCommand) == true
        )
        check(
            "steps: StepExecutor refuses Drive steps in Background",
            results["move"]?.status == .denied && results["move"]?.detail == "drive_required"
        )
        check(
            "steps: StepExecutor returns staleTarget when the element moved",
            results["stale"]?.status == .staleTarget
        )
        check(
            "steps: StepExecutor holds and releases the mouse in Drive",
            results["hold"] == StepOutcome(status: .ok)
                && heldAfterHold == 1 && heldAfterRelease == 0
                && results["release"]?.status == .failed
        )
        check(
            "steps: the stop switch ends a running wait within 100 ms",
            stopOutcome?.status == .stopped && stopElapsed < 0.1
        )
        check(
            "steps: an unknown app name fails cleanly",
            MacStepExecutor.applicationURL(named: "daVinci-no-such-app-xyz") == nil
        )
    }

    // MARK: - Async and timing

    private static func asyncChecks(_ check: (String, Bool) -> Void) {
        let buttons = (0..<200).map { index in
            FakeNode(
                role: "AXButton",
                title: "Button \(index)",
                frame: CGRect(x: index % 20 * 20, y: index / 20 * 20, width: 18, height: 18)
            )
        }
        let window = FakeNode(role: "AXWindow", children: buttons)
        let app = application(focused: window)
        let backend = FakeBackend()
        backend.application = app
        let service = MacElementTableService(backend: backend)
        let mapping = MacFrameMapping.identity(size: CGSize(width: 1000, height: 1000))

        var buildTimes: [Double] = []
        let semaphore = DispatchSemaphore(value: 0)
        var rows: [String] = []
        var snapshotTimes: [Double] = []
        Task {
            var samples: [Double] = []
            for _ in 0..<100 {
                let start = ProcessInfo.processInfo.systemUptime
                let (elements, built) = await service.snapshot(pid: 77, mapping: mapping)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                samples.append(elapsed)
                if rows.isEmpty { rows = built }
                _ = elements
            }
            snapshotTimes = samples

            var direct: [Double] = []
            for _ in 0..<200 {
                let start = ProcessInfo.processInfo.systemUptime
                let elements = MacElementReader.elements(in: app)
                direct.append(ProcessInfo.processInfo.systemUptime - start)
                if elements.isEmpty { direct[direct.count - 1] = 1 }
            }
            buildTimes = direct
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }

        let p95Direct = percentile(buildTimes, 0.95)
        let p95Service = percentile(snapshotTimes, 0.95)
        print(String(format: "elements: table build p95 %.3f ms (reader), %.3f ms (service)", p95Direct * 1000, p95Service * 1000))
        check(
            "elements: the 200-element table builds in ≤ 30 ms p95",
            p95Direct <= 0.030 && p95Service <= 0.030
        )
        check(
            "elements: rows render through the mapping",
            rows.count == 200 && rows.first == "#1 button \"Button 0\" @0,0,18,18"
        )
    }

    private static func percentile(_ samples: [Double], _ fraction: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * fraction).rounded(.up)))
        return sorted[index]
    }

    private static func expectation(
        timeout: TimeInterval,
        _ body: @escaping (@escaping (MacActionResult) -> Void) -> Void
    ) -> MacActionResult? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: MacActionResult?
        var finished = false
        body { value in
            result = value
            finished = true
            semaphore.signal()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !finished, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        _ = semaphore.wait(timeout: .now())
        return result
    }
}
