import UIKit
import XCTest

/// Walks through the app against `fake-server.py` and keeps a picture of every screen. Light or dark is up to
/// the simulator: xcodebuild ignores `XCUIDevice.appearance`.
/// They run in alphabetical order. An account comes first, to see what someone gets who updates the app.
final class ScreensTests: XCTestCase {
    private let app = XCUIApplication()
    /// What the last picture showed, without the clock.
    private var shown: Data?

    override func setUp() {
        continueAfterFailure = false
    }

    /// What was on screen when something failed, for whoever only has the log.
    override func record(_ issue: XCTIssue) {
        if app.state == .runningForeground { print("On screen: \(app.debugDescription)") }
        super.record(issue)
    }

    /// Introduction, first clip, reminders, sign-in. The clip is taken before there is an account, and
    /// must be there once there is one.
    func testFirstRun() {
        app.launchArguments = ["-fresh"]
        app.launch()

        XCTAssert(title("one clip").waitForExistence(timeout: 20))
        keep("01 take")
        app.buttons["Next"].firstMatch.tap()
        XCTAssert(app.buttons["Skip to the camera"].waitForExistence(timeout: 5))
        keep("02 it stops")
        app.buttons["Next"].firstMatch.tap()
        XCTAssert(app.buttons["Take the first clip"].waitForExistence(timeout: 5))
        keep("03 play")

        app.buttons["Take the first clip"].tap()
        waitForCamera()
        keep("04 camera")
        app.buttons["Take clip"].tap()
        XCTAssert(app.buttons["Use clip"].waitForExistence(timeout: 10))
        keep("05 first clip")
        app.buttons["Use clip"].tap()

        XCTAssert(app.buttons["Allow reminders"].waitForExistence(timeout: 20))
        keep("06 reminders")
        app.buttons["Allow reminders"].tap()
        XCTAssert(allow { self.title("day one").exists })
        keep("07 sign in")

        // Closed before signing in: nothing is lost, and nothing is asked twice...
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssert(title("day one").waitForExistence(timeout: 20))

        // Sign in with Apple needs a person...
        app.terminate()
        signIn(as: "new-\(UUID())")
        XCTAssert(app.buttons["Take another"].waitForExistence(timeout: 20), "today's clip is lost, or asked for again")
        XCTAssert(app.descendants(matching: .any)["1 clip"].exists)
        keep("08 home on day one")
    }

    /// "Later" to the camera still leads to an app that opens on the camera button.
    func testFirstRunWithoutClip() {
        app.launchArguments = ["-fresh"]
        app.launch()
        app.buttons["Next"].firstMatch.tap()
        XCTAssert(app.buttons["Skip to the camera"].waitForExistence(timeout: 5))
        app.buttons["Skip to the camera"].tap()
        waitForCamera()
        keep("30 camera, before later")
        app.buttons["Later"].tap()
        XCTAssert(app.buttons["Allow reminders"].waitForExistence(timeout: 20))
        keep("31 reminders, after later")
        app.buttons["Allow reminders"].tap()
        XCTAssert(allow { self.title("make it").exists })
        keep("32 sign in, without a clip")

        app.terminate()
        app.launchArguments = []
        signIn(as: "new-\(UUID())")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        keep("33 home, without a clip")
    }

    func testAccountWithOneTrack() {
        signIn(as: "one")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        keep("10 home")
        app.swipeUp()
        keep("12 home, further down")
        app.swipeDown()
        app.buttons["Play"].firstMatch.tap()
        XCTAssert(app.buttons["Make a video"].waitForExistence(timeout: 10))
        keep("13 player")
        XCTAssert(app.buttons["Make a video"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
        app.buttons["Make a video"].tap()
        XCTAssert(app.buttons["Share video"].waitForExistence(timeout: 120))
        goBack()

        app.buttons["Take today’s clip"].tap()
        waitForCamera()
        keep("14 camera")
        app.buttons["Show the end of the last clip"].tap()
        keep("14b camera over the end of the last clip")
        app.buttons["Close"].tap()

        open("Customize")
        XCTAssert(app.buttons["Random time"].waitForExistence(timeout: 10))
        keep("15 customize")
        app.buttons["Cancel"].tap()
        open("Settings")
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        keep("16 settings")
        app.buttons["Connect an AI agent"].tap()
        XCTAssert(app.buttons["Copy the prompt"].waitForExistence(timeout: 10))
        keep("17 connect an agent")
        let copyURL = app.buttons["Copy the MCP URL"]
        scroll(to: copyURL)
        copyURL.tap()
        XCTAssert(app.buttons["Copied"].waitForExistence(timeout: 5))
        keep("17b connect with the MCP URL")
    }

    /// A tap opens a clip, and a long press still offers to delete it.
    func testClipFullScreen() {
        signIn(as: "one")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        let calendar = Calendar.current
        func daysAgo(_ days: Int) -> String {
            calendar.date(byAdding: .day, value: -days, to: Date())!.formatted(date: .abbreviated, time: .omitted)
        }
        let clip = app.buttons[daysAgo(5)]
        scroll(to: clip)
        clip.tap()
        let close = app.buttons["Close"]
        XCTAssert(close.waitForExistence(timeout: 10))
        XCTAssert(app.images[daysAgo(5)].waitForExistence(timeout: 10))
        keep("17 clip")

        app.swipeLeft()
        XCTAssert(app.images[daysAgo(6)].waitForExistence(timeout: 5), "no older clip after a swipe left")
        app.swipeRight()
        XCTAssert(app.images[daysAgo(5)].waitForExistence(timeout: 5), "no way back after a swipe right")

        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "a tap didn't hide the bar")
        middle.tap()
        XCTAssert(close.waitForExistence(timeout: 5))
        app.swipeDown()
        XCTAssert(close.waitForNonExistence(timeout: 5), "a swipe down didn't close the clip")
        XCTAssert(clip.isHittable)

        clip.press(forDuration: 1)
        XCTAssert(app.buttons["Delete"].waitForExistence(timeout: 5))
    }

    /// A clip that takes long to go up must not keep the camera open.
    func testSlowUpload() {
        signIn(as: "slow-\(UUID())")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        app.buttons["Take today’s clip"].tap()
        waitForCamera()
        app.buttons["Take clip"].tap()
        XCTAssert(app.buttons["Use clip"].waitForExistence(timeout: 10))
        app.buttons["Use clip"].tap()
        XCTAssert(app.buttons["Retake"].waitForNonExistence(timeout: 15), "the camera waits for the upload")
        XCTAssert(app.buttons["Take another"].waitForExistence(timeout: 5))
        let uploading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Uploading'")).firstMatch
        XCTAssert(uploading.waitForExistence(timeout: 5), "nothing says that the clip is still going up")
        keep("19 home, clip going up")
        XCTAssert(uploading.waitForNonExistence(timeout: 60), "the upload never ended")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'waiting to upload'")).firstMatch.exists)
        XCTAssert(app.buttons["Take another"].exists)
    }

    /// The copies are off until someone asks for them. The app says so when one fails.
    func testCopiesInApplePhotos() {
        app.resetAuthorizationStatus(for: .photos)
        signIn(as: "album-\(UUID())")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        open("Customize")
        let copies = app.switches["Also save to Apple Photos"]
        scroll(to: copies)
        XCTAssertEqual(copies.value as? String, "0")
        keep("40 customize, storage")
        turnOn(copies)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let access = springboard.buttons["Allow Full Access"].firstMatch
        XCTAssert(access.waitForExistence(timeout: 30), "iOS didn't ask for the library")
        access.tap()
        XCTAssert(copies.waitForExistence(timeout: 10))
        XCTAssertEqual(copies.value as? String, "1")
        saveAndFilmClip()
        keep("41 home, after a copy")

        open("Customize")
        scroll(to: copies)
        XCTAssertEqual(copies.value as? String, "1", "the choice was forgotten, or the copy failed")
    }

    /// iOS never asks the same question twice, so a refusal has to lead to Settings.
    func testCopiesRefused() {
        app.resetAuthorizationStatus(for: .photos)
        signIn(as: "album-\(UUID())")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        open("Customize")
        let copies = app.switches["Also save to Apple Photos"]
        scroll(to: copies)
        turnOn(copies)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let refuse = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        XCTAssert(refuse.waitForExistence(timeout: 30), "iOS didn't ask for the library")
        refuse.tap()
        let off = app.alerts["Photos access is off"]
        XCTAssert(off.waitForExistence(timeout: 10))
        XCTAssert(off.buttons["Open Settings"].exists)
        keep("44 photos access is off")
        off.buttons["Not now"].tap()
        XCTAssertEqual(copies.value as? String, "0")

        // The second time, the app asks only to add clips, which iOS still puts to the person...
        turnOn(copies)
        let add = springboard.buttons["Allow"].firstMatch
        XCTAssert(add.waitForExistence(timeout: 10), "iOS didn't ask to only add to the library")
        add.tap()
        XCTAssert(app.buttons["Open Settings"].waitForExistence(timeout: 10), "nothing says that there is no album")
        XCTAssertEqual(copies.value as? String, "1")
        keep("45 copies without an album")
        saveAndFilmClip()
        open("Customize")
        scroll(to: copies)
        XCTAssertEqual(copies.value as? String, "1", "the choice was forgotten, or the copy failed")
    }

    private func saveAndFilmClip() {
        // On iPhone Duo the bar with Cancel and Save goes away when the list scrolls...
        for _ in 0..<8 where !app.buttons["Save"].exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)),
                       withVelocity: .default, thenHoldForDuration: 0.2)
        }
        app.buttons["Save"].tap()

        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 10))
        app.buttons["Take today’s clip"].tap()
        waitForCamera()
        app.buttons["Take clip"].tap()
        XCTAssert(app.buttons["Use clip"].waitForExistence(timeout: 10))
        app.buttons["Use clip"].tap()
        XCTAssert(app.buttons["Take another"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 5), "the clip wasn't copied")
    }

    /// A Live Photo of three seconds becomes a clip by itself, and a video of six is cut by hand. Both are put in the
    /// simulator's library beforehand, and keep the day they were filmed. Named to run before the tests that save clips
    /// to the library, where this would pick one of those.
    func testAddingFromTheLibrary() {
        app.resetAuthorizationStatus(for: .photos)
        signIn(as: "album-\(UUID())")
        XCTAssert(app.buttons["Take today’s clip"].waitForExistence(timeout: 20))
        XCTAssert(app.descendants(matching: .any)["8 clips"].exists)
        open("Add videos and Live Photos")

        func inLibrary(_ kind: String) -> XCUIElement {
            app.images.matching(NSPredicate(format: "label BEGINSWITH[c] %@", kind)).firstMatch
        }
        XCTAssert(inLibrary("Live Photo").waitForExistence(timeout: 30), "no Live Photo in the library")
        inLibrary("Live Photo").tap()
        inLibrary("Video").tap()
        keep("60 picking from the library")
        app.buttons["Add"].firstMatch.tap()
        let access = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"].firstMatch
        XCTAssert(access.waitForExistence(timeout: 30), "iOS didn't ask for the library")
        access.tap()

        let add = app.buttons["Add this moment"]
        XCTAssert(add.waitForExistence(timeout: 60), "the long video didn't come up to be cut")
        keep("61 cutting a long video")
        app.buttons["Half a second later"].tap()
        add.tap()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 moment added'")).firstMatch.waitForExistence(timeout: 60))
        app.buttons["Done"].tap()

        XCTAssert(app.descendants(matching: .any)["10 clips"].waitForExistence(timeout: 30), "not both were added")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        for day in [3, 5] {
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day))!
            scroll(to: app.buttons[date.formatted(date: .abbreviated, time: .omitted)])
        }
        keep("62 home, with what was imported")
    }

    func testAccountWithSeveralTracks() {
        signIn(as: "several")
        XCTAssert(app.staticTexts["Luna"].waitForExistence(timeout: 20))
        keep("20 tracks")
        app.staticTexts["Luna"].tap()
        XCTAssert(app.buttons["Take another"].waitForExistence(timeout: 10))
        keep("22 track")
        goBack()
        app.buttons["Add"].tap()
        app.buttons["New track"].tap()
        XCTAssert(app.textFields["Name"].waitForExistence(timeout: 10))
        keep("23 new track")
    }

    /// A long press on the app's icon offers each track by name, whether the app is running or not.
    func testShortcutsOnTheIcon() {
        signIn(as: "several")
        XCTAssert(app.staticTexts["Luna"].waitForExistence(timeout: 20))
        openShortcuts()
        keep("50 shortcuts on the icon")
        shortcut("Rex").tap()
        waitForCamera()
        XCTAssert(app.buttons["Rex"].isSelected)
        keep("51 camera from a shortcut")
        app.buttons["Me"].tap()
        XCTAssert(app.buttons["Me"].isSelected)
        app.buttons["Close"].tap()

        // With something else open...
        app.buttons["Settings"].tap()
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        openShortcuts()
        shortcut("Luna").tap()
        waitForCamera()
        XCTAssert(app.buttons["Luna"].isSelected)
        app.buttons["Close"].tap()

        // The icon starts the app without the account the tests pass on, so that is as far as a cold start gets here.
    }

    /// The locked camera, shown in the app because the simulator has no lock. Its clips must end up in their tracks.
    func testLockedCamera() throws {
        signIn(as: "several")
        XCTAssert(app.staticTexts["Luna"].waitForExistence(timeout: 20))
        let before = try XCTUnwrap(clips(of: "Luna"))
        app.terminate()

        app.launchArguments = ["-locked-camera"]
        app.launch()
        waitForCamera()
        XCTAssert(app.buttons["Luna"].waitForExistence(timeout: 10), "the locked camera doesn't know the tracks")
        app.buttons["Luna"].tap()
        keep("52 locked camera")
        app.buttons["Take clip"].tap()
        XCTAssert(app.buttons["Take another"].waitForExistence(timeout: 10))
        keep("53 locked camera, clip saved")
        // Closed without another tap, as when someone locks the phone.
        app.terminate()

        app.launchArguments = []
        app.launch()
        let start = Date()
        while clips(of: "Luna") != before + 1, Date().timeIntervalSince(start) < 30 { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertEqual(clips(of: "Luna"), before + 1, "the clip isn't in Luna's track")
        keep("54 clip from the Lock Screen in its track")
    }

    /// From its row in the list; nil until that is there.
    private func clips(of track: String) -> Int? {
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "\\Q\(track)\\E, [0-9]+ clips?.*")).firstMatch
        guard row.exists else { return nil }
        return Int(row.label.components(separatedBy: ", ")[1].prefix { $0.isNumber })
    }

    /// A tap on a switch gets lost at times...
    private func turnOn(_ toggle: XCUIElement) {
        for _ in 0..<3 where toggle.value as? String != "1" {
            toggle.switches.firstMatch.tap()
            let isOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
            _ = XCTWaiter.wait(for: [isOn], timeout: 5)
        }
        XCTAssertEqual(toggle.value as? String, "1", "the switch stays off")
    }

    /// The home button does nothing on iPhone Duo, where the home screen has to be asked for. Again when the long press
    /// opens nothing, and a page further when the icon isn't on the one that shows.
    private func openShortcuts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Several at times, on pages that don't show: those have no frame, and asking whether one can be tapped fails.
        func iconInView(within seconds: Double) -> XCUIElement? {
            let (start, screen) = (Date(), springboard.frame)
            repeat {
                let all = springboard.icons.matching(identifier: "& encore").allElementsBoundByIndex
                if let found = all.first(where: { $0.exists && !$0.frame.isEmpty && screen.contains($0.frame) && $0.isHittable }) { return found }
                Thread.sleep(forTimeInterval: 1)
            } while Date().timeIntervalSince(start) < seconds
            return nil
        }
        let offered = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch
        var isHome = false
        for _ in 0..<4 {
            if !isHome {
                XCUIDevice.shared.press(.home)
                if iconInView(within: 5) == nil { springboard.activate() }
            }
            guard let icon = iconInView(within: 10) else {
                springboard.swipeLeft()
                isHome = true // Home again would go back to the first page.
                continue
            }
            icon.press(forDuration: 1.5)
            if offered.waitForExistence(timeout: 10) { return }
            isHome = false
        }
        XCTFail("no shortcuts on the icon: \(springboard.debugDescription)")
    }

    private func shortcut(_ name: String) -> XCUIElement {
        let button = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssert(button.waitForExistence(timeout: 10), "no shortcut for \(name)")
        return button
    }

    private func signIn(as account: String) {
        app.launchEnvironment["AND_ENCORE_TOKEN"] = account
        app.launch()
        // Whoever never went through the first run gets the explanation here, once...
        if app.buttons["Allow reminders"].waitForExistence(timeout: 6) {
            keep("09 reminders, for someone who already has an account")
            app.buttons["Allow reminders"].tap()
            XCTAssert(allow { !self.app.buttons["Allow reminders"].exists })
        }
    }

    /// Big type is shown in lowercase, and read out that way too.
    private func title(_ start: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", start)).firstMatch
    }

    /// In small steps along the edge: a swipe can carry an element past the top, under the bar with the buttons,
    /// where a tap doesn't reach it.
    private func scroll(to element: XCUIElement) {
        let top = app.windows.firstMatch.frame.height * 0.2, bottom = app.windows.firstMatch.frame.height * 0.9
        func isInView() -> Bool { element.exists && element.frame.midY > top && element.frame.midY < bottom }
        _ = element.waitForExistence(timeout: 5)
        for _ in 0..<12 where !isInView() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.45)),
                       withVelocity: .default, thenHoldForDuration: 0.2)
        }
        XCTAssert(isInView(), "\(element) isn't there")
    }

    private func open(_ item: String) {
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        app.buttons["More"].firstMatch.tap()
        XCTAssert(app.buttons[item].waitForExistence(timeout: 5))
        app.buttons[item].tap()
    }

    /// On iPhone Duo the button sits at the side of the screen, outside the navigation bar.
    private func goBack() {
        let named = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        (named.waitForExistence(timeout: 5) ? named : app.navigationBars.buttons.firstMatch).tap()
    }

    private func waitForCamera() {
        let shutter = app.buttons["Take clip"]
        XCTAssert(allow { shutter.exists && shutter.isEnabled }, "no camera")
    }

    /// iOS asks once per simulator, and on a busy machine it asks late. So this says yes whenever the question
    /// comes, until the app has moved on. False if it never does.
    private func allow(until isDone: () -> Bool) -> Bool {
        let button = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch // iOS 27 lists it more than once.
        let start = Date()
        while !isDone() {
            guard Date().timeIntervalSince(start) < 60 else { return false }
            if button.waitForExistence(timeout: 1) { button.tap() }
        }
        return true
    }

    /// An element that exists isn't always on screen yet: what is drawn can lag seconds behind on a busy
    /// machine. So this waits for a picture that differs from the last one. If none comes, the app is stuck
    /// on the old screen, whatever its elements say.
    private func keep(_ name: String) {
        let start = Date()
        while content(of: XCUIScreen.main.screenshot()) == shown, Date().timeIntervalSince(start) < 30 {
            Thread.sleep(forTimeInterval: 0.5)
        }
        print("Screen \(name): \(Date().ISO8601Format()), new after \(Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)))) s")
        Thread.sleep(forTimeInterval: 2) // Animations and pictures.

        let screenshot = XCUIScreen.main.screenshot()
        let picture = XCTAttachment(screenshot: screenshot)
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
        let new = content(of: screenshot)
        XCTAssert(new != shown, "still shows the screen before \(name)")
        shown = new
    }

    private func content(of screenshot: XCUIScreenshot) -> Data? {
        guard let image = screenshot.image.cgImage else { return nil }
        let statusBar = image.height / 14
        return image.cropping(to: CGRect(x: 0, y: statusBar, width: image.width, height: image.height - statusBar))
            .flatMap { UIImage(cgImage: $0).pngData() }
    }
}
