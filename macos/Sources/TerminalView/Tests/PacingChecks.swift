import CoreGraphics
import QuartzCore

/// A display link that only moves when a test says so. It records start and
/// stop transitions so the idle rule can be checked without a window.
@MainActor
private final class FakeDisplayLink: TerminalDisplayLink {
    private(set) var isRunning = false
    private(set) var starts = 0
    private(set) var stops = 0

    func start() {
        guard !isRunning else { return }
        isRunning = true
        starts += 1
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        stops += 1
    }
}

@MainActor
enum PacingChecks {
    static func run(_ check: (String, Bool, String) -> Void) {
        let report: (String, Bool) -> Void = { name, condition in
            check(name, condition, "")
        }
        runPacerTests(report)
        runDriverTests(report)
        runPresentationTests(report)
        runViewPacingTests(report)
    }

    private static func runPacerTests(_ check: (String, Bool) -> Void) {
        var pacer = TerminalFramePacer()
        check("a fresh pacer is idle", pacer.isIdle)

        check("an idle frame presents immediately", pacer.requestFrame() == .presentNow)
        check("the idle fast path starts the link", pacer.isDisplayLinkRunning)
        check("the pending frame is retained", pacer.hasPendingFrame)

        let generation = pacer.pendingGeneration
        pacer.didPresent(consuming: generation)
        check("a present clears its pending frame", !pacer.hasPendingFrame)
        check("the first empty tick stops the link", pacer.displayLinkFired() == .none)
        check("an idle pacer has a paused link", !pacer.isDisplayLinkRunning)
        check("an idle pacer is idle again", pacer.isIdle)
        for _ in 0..<10 {
            check("idle ticks draw nothing", pacer.displayLinkFired() == .none)
        }
        check("idle ticks never restart the link", !pacer.isDisplayLinkRunning)

        var burst = TerminalFramePacer()
        check("the first burst frame presents now", burst.requestFrame() == .presentNow)
        check("the second burst frame waits for a tick",
              burst.requestFrame() == .waitForDisplayLink)
        check("the third burst frame also waits",
              burst.requestFrame() == .waitForDisplayLink)
        check("a burst keeps one pending frame", burst.hasPendingFrame)
        check("the tick draws the latest burst state",
              burst.displayLinkFired() == .presentNow)
        let latest = burst.pendingGeneration
        burst.didPresent(consuming: latest)
        check("the latest burst present clears the pending frame", !burst.hasPendingFrame)
        check("a second burst tick stops the link", burst.displayLinkFired() == .none)

        var stale = TerminalFramePacer()
        _ = stale.requestFrame()
        let firstGeneration = stale.pendingGeneration
        _ = stale.requestFrame()
        stale.didPresent(consuming: firstGeneration)
        check("a late present keeps newer damage pending", stale.hasPendingFrame)
        check("newer damage draws on the next tick", stale.displayLinkFired() == .presentNow)
        stale.didPresent(consuming: stale.pendingGeneration)
        check("the newest present clears the pending frame", !stale.hasPendingFrame)

        var failed = TerminalFramePacer()
        _ = failed.requestFrame()
        let failedGeneration = failed.pendingGeneration
        failed.didSkipPresent()
        check("a skipped present keeps the frame pending", failed.hasPendingFrame)
        check("a skipped present retries on the tick", failed.displayLinkFired() == .presentNow)
        failed.didPresent(consuming: failedGeneration)
        check("the retry finally clears the frame", !failed.hasPendingFrame)

        var hidden = TerminalFramePacer()
        check("hiding stops the link", hidden.setVisible(false) == .none)
        check("a hidden request is recorded but not drawn",
              hidden.requestFrame() == .none)
        check("a hidden view keeps the link paused", !hidden.isDisplayLinkRunning)
        check("a hidden view keeps its pending frame", hidden.hasPendingFrame)
        for _ in 0..<10 {
            check("hidden ticks draw nothing", hidden.displayLinkFired() == .none)
        }
        check("hidden ticks never restart the link", !hidden.isDisplayLinkRunning)
        check("becoming visible draws immediately", hidden.setVisible(true) == .presentNow)
        check("becoming visible restarts the link", hidden.isDisplayLinkRunning)

        var asleep = TerminalFramePacer()
        _ = asleep.setAsleep(true)
        check("a sleeping request is not drawn", asleep.requestFrame() == .none)
        check("sleep keeps the link paused", !asleep.isDisplayLinkRunning)
        for _ in 0..<10 {
            check("sleeping ticks draw nothing", asleep.displayLinkFired() == .none)
        }
        check("sleeping ticks never restart the link", !asleep.isDisplayLinkRunning)
        check("waking presents the pending frame", asleep.setAsleep(false) == .presentNow)
        check("waking restarts the link", asleep.isDisplayLinkRunning)

        var synchronized = TerminalFramePacer()
        _ = synchronized.setSynchronized(true)
        check("synchronized output is not drawn", synchronized.requestFrame() == .none)
        check("synchronized output keeps the link paused", !synchronized.isDisplayLinkRunning)
        check("releasing synchronized output presents", synchronized.setSynchronized(false) == .presentNow)
        check("releasing synchronized output restarts the link", synchronized.isDisplayLinkRunning)

        var animation = TerminalFramePacer()
        check("enabling animation presents now", animation.setAnimating(true) == .presentNow)
        check("animation starts the link", animation.isDisplayLinkRunning)
        for _ in 0..<3 {
            check("an animation tick is a frame",
                  animation.displayLinkFired() == .presentNow)
        }
        check("disabling animation stops the idle link",
              animation.setAnimating(false) == .none)
        check("no links remain after the last animation",
              !animation.isDisplayLinkRunning)
        check("an animation-free pacer is idle", animation.isIdle)

        var occludedAnimation = TerminalFramePacer()
        _ = occludedAnimation.setAnimating(true)
        _ = occludedAnimation.setVisible(false)
        check("hiding stops an animation link", !occludedAnimation.isDisplayLinkRunning)
    }

    private static func runDriverTests(_ check: (String, Bool) -> Void) {
        let link = FakeDisplayLink()
        var presents = 0
        let driver = TerminalPacingDriver(link: link) {
            presents += 1
            return true
        }

        check("the driver starts with a paused link", !driver.isDisplayLinkRunning)
        check("an idle request presents once", driver.requestFrame() == .presentNow)
        check("the driver present closure ran", presents == 1)
        check("the driver started its link", link.isRunning && link.starts == 1)
        check("the driver consumed the pending frame", !driver.pacer.hasPendingFrame)

        check("an empty driver tick stops the link", driver.displayLinkFired() == .none)
        check("the driver link is paused when idle", !link.isRunning)
        let starts = link.starts
        let presentsBeforeIdle = presents
        for _ in 0..<20 {
            _ = driver.displayLinkFired()
        }
        check("idle driver ticks present nothing", presents == presentsBeforeIdle)
        check("idle driver ticks do not restart the link", link.starts == starts)

        let burstLink = FakeDisplayLink()
        var burstPresents = 0
        let burst = TerminalPacingDriver(link: burstLink) {
            burstPresents += 1
            return true
        }
        _ = burst.requestFrame()
        _ = burst.requestFrame()
        _ = burst.requestFrame()
        check("a burst presents only once before the tick", burstPresents == 1)
        _ = burst.displayLinkFired()
        check("a burst tick presents the latest state once", burstPresents == 2)
        _ = burst.displayLinkFired()
        check("a burst stops after the first empty tick", !burstLink.isRunning)

        let skipLink = FakeDisplayLink()
        var skipAttempts = 0
        let skipping = TerminalPacingDriver(link: skipLink) {
            skipAttempts += 1
            return false
        }
        _ = skipping.requestFrame()
        check("a failed present is attempted once", skipAttempts == 1)
        check("a failed present keeps the frame pending", skipping.pacer.hasPendingFrame)
        check("a failed present keeps the link running", skipLink.isRunning)
        check("the next tick retries the failed present",
              skipping.displayLinkFired() == .presentNow)
        check("the failed present was retried", skipAttempts == 2)

        let resumeLink = FakeDisplayLink()
        var resumePresents = 0
        let resume = TerminalPacingDriver(link: resumeLink) {
            resumePresents += 1
            return true
        }
        _ = resume.setVisible(false)
        _ = resume.requestFrame()
        check("a hidden driver presents nothing", resumePresents == 0)
        check("a hidden driver keeps its link paused", !resumeLink.isRunning)
        check("a visible driver presents the pending frame",
              resume.setVisible(true) == .presentNow)
        check("the resumed driver presented once", resumePresents == 1)
        check("the resumed driver started its link", resumeLink.isRunning)

        let sleepLink = FakeDisplayLink()
        let sleeping = TerminalPacingDriver(link: sleepLink) { true }
        _ = sleeping.setAsleep(true)
        _ = sleeping.requestFrame()
        check("a sleeping driver keeps its link paused", !sleepLink.isRunning)
        check("a waking driver presents", sleeping.setAsleep(false) == .presentNow)
        check("a waking driver restarts its link", sleepLink.isRunning)

        let reentrantLink = FakeDisplayLink()
        var reentrantPresents = 0
        var requestAgain = false
        var reentrant: TerminalPacingDriver!
        reentrant = TerminalPacingDriver(link: reentrantLink) {
            reentrantPresents += 1
            if requestAgain {
                requestAgain = false
                _ = reentrant.requestFrame()
            }
            return true
        }
        requestAgain = true
        _ = reentrant.requestFrame()
        check("reentrant damage during present is kept",
              reentrant.pacer.hasPendingFrame)
        check("the next tick draws reentrant damage",
              reentrant.displayLinkFired() == .presentNow)
        check("the reentrant damage was presented", reentrantPresents == 2)
    }

    private static func runViewPacingTests(_ check: (String, Bool) -> Void) {
        let link = FakeDisplayLink()
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 80, height: 16))
        view.installDisplayLink(link)
        check("an installed link starts paused", !link.isRunning)

        view.invalidateFrame()
        check("idle damage starts the installed link", link.isRunning)

        view.isRenderVisible = false
        view.invalidateFrame()
        check("hiding pauses the installed link", !link.isRunning)
        view.isRenderVisible = true
        check("becoming visible resumes the installed link", link.isRunning)
        _ = view.displayLinkFired()
        check("the resumed link stops after its empty tick", !link.isRunning)

        view.setAsleep(true)
        view.invalidateFrame()
        check("sleep pauses the installed link", !link.isRunning)
        view.setAsleep(false)
        check("waking resumes the installed link", link.isRunning)
        _ = view.displayLinkFired()

        view.setSynchronizedOutput(true)
        view.invalidateFrame()
        check("synchronized output pauses the installed link", !link.isRunning)
        view.setSynchronizedOutput(false)
        check("releasing synchronized output resumes the installed link", link.isRunning)
    }

    private static func runPresentationTests(_ check: (String, Bool) -> Void) {
        let two = TerminalPresentationConfiguration(maximumDrawableCount: 2)
        let three = TerminalPresentationConfiguration(maximumDrawableCount: 3)
        check("two drawables are allowed", two.maximumDrawableCount == 2)
        check("three drawables are allowed", three.maximumDrawableCount == 3)
        check("one drawable clamps to two",
              TerminalPresentationConfiguration(maximumDrawableCount: 1).maximumDrawableCount == 2)
        check("four drawables clamp to three",
              TerminalPresentationConfiguration(maximumDrawableCount: 4).maximumDrawableCount == 3)
        check("transaction presentation is off by default", !two.presentsWithTransaction)

        let layer = CAMetalLayer()
        two.apply(to: layer)
        check("the configuration applies the drawable count", layer.maximumDrawableCount == 2)
        check("the configuration applies direct presentation", !layer.presentsWithTransaction)
        three.withTransaction.apply(to: layer)
        check("three drawables apply", layer.maximumDrawableCount == 3)
        check("transaction presentation applies", layer.presentsWithTransaction)
    }
}

private extension TerminalPresentationConfiguration {
    var withTransaction: TerminalPresentationConfiguration {
        TerminalPresentationConfiguration(
            maximumDrawableCount: maximumDrawableCount,
            presentsWithTransaction: true
        )
    }
}
