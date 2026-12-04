import DaVinciKit
import Foundation

/// App-runner checks for P17.6. They use scripted engine images so no daemon,
/// SSH connection or terminal stream is needed.
@MainActor
public enum RemoteVersionBridgeChecks {
    public static func run(_ check: (String, Bool) -> Void) {
        buildChecks(check)
        registryChecks(check)
        currentChecks(check)
        previousChecks(check)
        updateChecks(check)
        fallbackChecks(check)
        isolationChecks(check)
        choiceChecks(check)
    }

    private static func build(_ text: String) -> RemoteEngineBuild {
        RemoteEngineBuild(text)!
    }

    private static func engine(
        _ identifier: String,
        _ isolation: String
    ) -> RemoteMirrorEngine {
        RemoteMirrorEngine(build: build(identifier), isolationKey: isolation)!
    }

    private static func machine(_ text: String = "guest@mac.local") -> RemoteSSHHost {
        RemoteSSHHost(text)!
    }

    // MARK: - Engine identifiers

    private static func buildChecks(_ check: (String, Bool) -> Void) {
        check(
            "version bridge: a normal engine identifier is accepted",
            RemoteEngineBuild("libghostty-vt-1.0.2") != nil
        )
        check(
            "version bridge: every allowed character is accepted",
            RemoteEngineBuild("AZaz09._:+-") != nil
        )
        check("version bridge: an empty identifier is rejected", RemoteEngineBuild("") == nil)
        check(
            "version bridge: a space is rejected",
            RemoteEngineBuild("engine one") == nil
        )
        check("version bridge: a slash is rejected", RemoteEngineBuild("engine/one") == nil)
        check("version bridge: a newline is rejected", RemoteEngineBuild("engine\n") == nil)
        check("version bridge: a non-ASCII scalar is rejected", RemoteEngineBuild("café") == nil)
        check(
            "version bridge: the length bound is enforced",
            RemoteEngineBuild(String(repeating: "a", count: RemoteEngineBuild.maximumLength)) != nil
                && RemoteEngineBuild(String(repeating: "a", count: RemoteEngineBuild.maximumLength + 1)) == nil
        )

        let build = self.build("engine-1")
        check(
            "version bridge: an engine image needs a nonempty isolation key",
            RemoteMirrorEngine(build: build, isolationKey: "") == nil
                && RemoteMirrorEngine(build: build, isolationKey: "image") != nil
        )
        check(
            "version bridge: an isolation key is bounded",
            RemoteMirrorEngine(
                build: build,
                isolationKey: String(repeating: "i", count: RemoteMirrorEngine.maximumIsolationKeyLength + 1)
            ) == nil
        )
    }

    // MARK: - Registry

    private static func registryChecks(_ check: (String, Bool) -> Void) {
        let current = engine("engine-2", "current-image")
        let previous = engine("engine-1", "previous-image")
        let registry = RemoteEngineRegistry(current: current, previous: [previous])
        check(
            "version bridge: the current engine resolves exactly",
            registry.engine(for: build("engine-2")) == current
        )
        check(
            "version bridge: the previous engine resolves exactly",
            registry.engine(for: build("engine-1")) == previous
        )
        check(
            "version bridge: an unknown build has no engine",
            registry.engine(for: build("engine-0")) == nil
        )
        check(
            "version bridge: previous builds keep their order",
            registry.previousBuilds == [build("engine-1")]
        )

        let duplicated = RemoteEngineRegistry(
            current: current,
            previous: [previous, engine("engine-1", "another-image"), current]
        )
        check(
            "version bridge: duplicate previous builds collapse",
            duplicated.previous.count == 1 && duplicated.previous.first == previous
        )
        check(
            "version bridge: the current build is not also previous",
            duplicated.previousBuilds == [build("engine-1")]
        )
    }

    // MARK: - Current and previous engines

    private static func currentChecks(_ check: (String, Bool) -> Void) {
        let current = engine("engine-2", "current-image")
        let host = ScriptedHost(
            registry: RemoteEngineRegistry(
                current: current,
                previous: [engine("engine-1", "previous-image")]
            )
        )
        let bridge = RemoteVersionBridge(host: host)
        let choice = bridge.resolve(machine: machine(), daemonBuild: build("engine-2"))

        check("version bridge: a matching daemon uses the current engine", choice == .current(current))
        check("version bridge: a matching daemon allows a terminal stream", choice.allowsTerminalStream)
        check("version bridge: control is always available", choice.allowsControl)
        check("version bridge: a matching daemon ends no sessions", !choice.endsSessions)
        check("version bridge: a matching daemon has no fallback", choice.fallback == nil)
        check(
            "version bridge: only the requested image is loaded",
            host.loaded == [current]
        )
    }

    private static func previousChecks(_ check: (String, Bool) -> Void) {
        let previous = engine("engine-1", "previous-image")
        let host = ScriptedHost(
            registry: RemoteEngineRegistry(
                current: engine("engine-2", "current-image"),
                previous: [previous]
            )
        )
        let bridge = RemoteVersionBridge(host: host)
        let choice = bridge.resolve(machine: machine(), daemonBuild: build("engine-1"))

        check("version bridge: a previous daemon uses the previous engine", choice == .previous(previous))
        check(
            "version bridge: the previous engine keeps its isolated image",
            choice.engine?.isolationKey == "previous-image"
        )
        check("version bridge: a previous daemon still allows a terminal stream", choice.allowsTerminalStream)
        check("version bridge: a previous daemon ends no sessions", !choice.endsSessions)
        check("version bridge: the previous image is the one loaded", host.loaded == [previous])
    }

    // MARK: - App update

    private static func updateChecks(_ check: (String, Bool) -> Void) {
        let oldEngine = engine("engine-1", "engine-1-image")
        let oldApp = RemoteEngineRegistry(current: oldEngine)
        let oldHost = ScriptedHost(registry: oldApp)
        let oldChoice = RemoteVersionBridge(host: oldHost)
            .resolve(machine: machine(), daemonBuild: build("engine-1"))
        check("version bridge: the old app attached with its current engine", oldChoice == .current(oldEngine))

        // The app updates and keeps the old current engine as the previous one.
        let newCurrent = engine("engine-2", "engine-2-image")
        let updatedHost = ScriptedHost(
            registry: RemoteEngineRegistry(current: newCurrent, previous: [oldEngine])
        )
        let bridge = RemoteVersionBridge(host: updatedHost)

        let unchangedMachine = bridge.resolve(machine: machine(), daemonBuild: build("engine-1"))
        check(
            "version bridge: an app update does not strand a previous-release machine",
            unchangedMachine == .previous(oldEngine)
                && unchangedMachine.allowsTerminalStream
                && !unchangedMachine.endsSessions
        )
        let updatedMachine = bridge.resolve(machine: machine(), daemonBuild: build("engine-2"))
        check("version bridge: an updated machine uses the new engine", updatedMachine == .current(newCurrent))
        check(
            "version bridge: each machine loads only its own engine image",
            updatedHost.loaded == [oldEngine, newCurrent]
        )
    }

    // MARK: - Fallback

    private static func fallbackChecks(_ check: (String, Bool) -> Void) {
        let current = engine("engine-2", "current-image")
        let previous = engine("engine-1", "previous-image")
        let host = ScriptedHost(
            registry: RemoteEngineRegistry(current: current, previous: [previous])
        )
        let choice = RemoteVersionBridge(host: host)
            .resolve(machine: machine("guest@old-mac.local"), daemonBuild: build("engine-0"))

        guard case .plainText(let fallback) = choice else {
            check("version bridge: an unknown engine falls back to plain text", false)
            return
        }
        check("version bridge: an unknown engine falls back to plain text", true)
        check("version bridge: plain text still allows control", choice.allowsControl)
        check("version bridge: plain text opens no terminal stream", !choice.allowsTerminalStream)
        check("version bridge: plain text ends no sessions", !choice.endsSessions)
        check("version bridge: the fallback names the daemon build", fallback.daemonBuild == build("engine-0"))
        check("version bridge: the fallback lists the bundled current build", fallback.bundledCurrent == build("engine-2"))
        check("version bridge: the fallback lists the bundled previous build", fallback.bundledPrevious == [build("engine-1")])
        check(
            "version bridge: the fallback names the machine",
            fallback.message.contains("guest@old-mac.local")
        )
        check(
            "version bridge: keeping plain text is the default",
            fallback.defaultChoice == .keepPlainText
                && fallback.options.first?.choice == .keepPlainText
        )
        check("version bridge: no image is loaded without an exact build", host.loaded.isEmpty)

        let noPrevious = RemoteVersionBridge(
            host: ScriptedHost(registry: RemoteEngineRegistry(current: current))
        ).resolve(machine: machine(), daemonBuild: build("engine-0"))
        check(
            "version bridge: a fallback works without a previous engine",
            noPrevious.fallback?.bundledPrevious.isEmpty == true
        )
    }

    // MARK: - Isolation guard

    private static func isolationChecks(_ check: (String, Bool) -> Void) {
        let current = engine("engine-2", "current-image")
        let previous = engine("engine-1", "previous-image")

        let missing = ScriptedHost(
            registry: RemoteEngineRegistry(current: current, previous: [previous])
        )
        missing.returnsNil = true
        let missingChoice = RemoteVersionBridge(host: missing)
            .resolve(machine: machine(), daemonBuild: build("engine-1"))
        check(
            "version bridge: a missing previous image falls back instead of stranding",
            missingChoice.fallback != nil && !missingChoice.allowsTerminalStream && !missingChoice.endsSessions
        )

        let wrongBuild = ScriptedHost(
            registry: RemoteEngineRegistry(current: current, previous: [previous])
        )
        wrongBuild.handles["engine-1"] = RemoteMirrorEngineHandle(
            build: build("engine-2"),
            isolationKey: "previous-image"
        )
        let wrongBuildChoice = RemoteVersionBridge(host: wrongBuild)
            .resolve(machine: machine(), daemonBuild: build("engine-1"))
        check(
            "version bridge: a handle for another build is refused",
            wrongBuildChoice.fallback != nil && !wrongBuildChoice.allowsTerminalStream
        )

        let wrongImage = ScriptedHost(
            registry: RemoteEngineRegistry(current: current, previous: [previous])
        )
        wrongImage.handles["engine-1"] = RemoteMirrorEngineHandle(
            build: build("engine-1"),
            isolationKey: "current-image"
        )
        let wrongImageChoice = RemoteVersionBridge(host: wrongImage)
            .resolve(machine: machine(), daemonBuild: build("engine-1"))
        check(
            "version bridge: a handle from another isolation slot is refused",
            wrongImageChoice.fallback != nil && !wrongImageChoice.allowsTerminalStream
        )

        let matching = ScriptedHost(
            registry: RemoteEngineRegistry(current: current, previous: [previous])
        )
        matching.handles["engine-1"] = RemoteMirrorEngineHandle(
            build: build("engine-1"),
            isolationKey: "previous-image"
        )
        let matchingChoice = RemoteVersionBridge(host: matching)
            .resolve(machine: machine(), daemonBuild: build("engine-1"))
        check(
            "version bridge: the exact isolated image is accepted",
            matchingChoice == .previous(previous)
        )
    }

    // MARK: - Named choice

    private static func choiceChecks(_ check: (String, Bool) -> Void) {
        let keep = RemoteVersionChoiceOption(choice: .keepPlainText)
        let install = RemoteVersionChoiceOption(choice: .installMatchingDaemon)
        check(
            "version bridge: keeping plain text changes nothing remotely",
            !keep.mayEndRemoteSessions
        )
        check(
            "version bridge: installing the daemon is the only choice that may end remote sessions",
            install.mayEndRemoteSessions
        )
        check(
            "version bridge: every choice is named",
            RemoteVersionChoice.allCases.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty }
        )

        let fallback = RemoteVersionFallback(
            machine: machine(),
            daemonBuild: build("engine-0"),
            bundledCurrent: build("engine-2"),
            bundledPrevious: [build("engine-1")]
        )
        check(
            "version bridge: the fallback offers exactly the two named choices",
            fallback.options.map(\.choice) == [.keepPlainText, .installMatchingDaemon]
        )
        check("version bridge: the fallback title explains the mismatch", !fallback.title.isEmpty)
    }
}

@MainActor
private final class ScriptedHost: RemoteMirrorEngineHost {
    private let registry: RemoteEngineRegistry
    var handles: [String: RemoteMirrorEngineHandle] = [:]
    var returnsNil = false
    private(set) var loaded: [RemoteMirrorEngine] = []

    init(registry: RemoteEngineRegistry) {
        self.registry = registry
    }

    func engineRegistry() -> RemoteEngineRegistry {
        registry
    }

    func loadMirrorEngine(_ engine: RemoteMirrorEngine) -> RemoteMirrorEngineHandle? {
        loaded.append(engine)
        guard !returnsNil else { return nil }
        return handles[engine.build.identifier]
            ?? RemoteMirrorEngineHandle(build: engine.build, isolationKey: engine.isolationKey)
    }
}
