import XCTest
import LocalAuthentication

@MainActor final class TembraUITests: XCTestCase {
    private var app: XCUIApplication!
    private var runID = ""
    override func setUp() async throws {
        await MainActor.run {
        continueAfterFailure = false
        runID = UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["TEMBRA_TEST_RUN"] = runID
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_CH"]
        app.launch()
        }
    }
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func wait(_ element: XCUIElement, _ seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), app.debugDescription, file: file, line: line)
    }
    private func waitForElapsed(_ minimum: String) {
        let elapsed = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@ AND label >= %@", "[0-9]{2}:[0-9]{2}:[0-9]{2}", minimum)).firstMatch
        wait(elapsed, 15)
    }
    private func dismissWelcome() {
        let button = app.buttons["welcome.dismiss"]
        if button.waitForExistence(timeout: 2) { button.tap() }
    }
    private func startRecording() {
        dismissWelcome()
        app.buttons["capture.start"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        if permission.waitForExistence(timeout: 3) {
            let allow = permission.buttons.matching(NSPredicate(format: "label == 'Autoriser' OR label == 'Allow' OR label == 'OK'" )).firstMatch
            if allow.exists { allow.tap() }
        }
        wait(app.buttons["capture.stop"], 15)
    }
    func testWelcomeSettingsPersistAcrossLaunches() {
        wait(app.buttons["welcome.dismiss"])
        screenshot("01-accueil-clair")
        app.buttons["welcome.dismiss"].tap()
        app.buttons["settings.open"].tap()
        wait(app.switches["Protéger avec Face ID"])
        XCTAssertTrue(app.staticTexts["Bouton Action"].exists)
        screenshot("02-reglages")
        app.buttons["Terminé"].tap()
        wait(app.buttons["capture.start"])
        app.terminate(); app.launch()
        XCTAssertFalse(app.buttons["welcome.dismiss"].exists)
        XCTAssertTrue(app.buttons["capture.start"].exists)
    }
    func testRecordPauseResumeRenameSearchPlaybackAndDelete() {
        startRecording()
        waitForElapsed("00:00:02")
        app.buttons["capture.pauseResume"].tap()
        wait(app.staticTexts["En pause"])
        screenshot("03-capture-en-pause")
        app.buttons["capture.pauseResume"].tap()
        wait(app.staticTexts["Enregistrement"].firstMatch)
        waitForElapsed("00:00:04")
        app.buttons["capture.stop"].tap()
        wait(app.buttons["capture.start"])
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session.'")).firstMatch
        wait(session); session.tap()
        app.buttons["session.rename"].tap()
        let field = app.alerts.textFields.firstMatch
        wait(field); field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        field.typeText("Échange fictif QA")
        app.alerts.buttons["Enregistrer"].tap()
        wait(app.staticTexts["Échange fictif QA"])
        app.buttons["player.toggle"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "player.toggle", "Pause")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["player.toggle"].tap()
        screenshot("04-seance")
        app.buttons["audio.export"].tap()
        wait(app.otherElements["ActivityListView"])
        XCTAssertEqual(app.otherElements["LP.CaptionBar.TopCaption"].label, "audio")
        screenshot("04b-export-audio")
        app.terminate(); app.launch()
        let search = app.searchFields.firstMatch
        wait(search); search.tap(); search.typeText("echange fictif")
        wait(app.staticTexts["Échange fictif QA"])
        screenshot("05-recherche-sans-accents")
        app.staticTexts["Échange fictif QA"].tap()
        let delete = app.buttons["session.delete"]
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        app.buttons["Supprimer de cet iPhone seulement"].tap()
        wait(app.buttons["capture.start"])
        XCTAssertFalse(app.staticTexts["Échange fictif QA"].exists)
    }

    func testAuthenticationUnavailableDoesNotEnableProtection() throws {
        var error: NSError?
        try XCTSkipIf(LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error), "Cet appareil permet l’authentification ; le scénario nécessite son indisponibilité.")
        app.buttons["settings.open"].tap()
        let toggle = app.switches["Protéger avec Face ID"]
        wait(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        wait(app.staticTexts["Accès verrouillé. Réessayez avec Face ID ou le code de l’iPhone."])
        XCTAssertEqual(toggle.value as? String, "0")
        screenshot("09-authentification-indisponible")
    }

    func testCaptureContinuesInBackground() {
        startRecording()
        waitForElapsed("00:00:02")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        wait(app.buttons["capture.stop"])
        waitForElapsed("00:00:05")
        app.buttons["capture.stop"].tap()
        wait(app.staticTexts["Enregistré"])
        screenshot("07-apres-arriere-plan")
    }
    func testDeniedMicrophoneDoesNotCreateSession() throws {
        // Run separately with simctl privacy revoke microphone ch.joey.tembra.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEMBRA_DENIED_MIC_TEST"] == "1", "Scénario exécuté séparément avec permission refusée.")
        dismissWelcome()
        app.buttons["capture.start"].tap()
        wait(app.alerts["Tembra"])
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Le microphone est désactivé")).firstMatch.exists)
        screenshot("08-permission-refusee")
        app.alerts.buttons["Compris"].tap()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session.'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["capture.start"].exists)
    }

    func testForcedTerminationPreservesInterruptedRecording() {
        startRecording()
        waitForElapsed("00:00:03")
        app.terminate(); app.launch()
        wait(app.staticTexts["Capture interrompue"])
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session.'")).firstMatch
        wait(session); session.tap()
        XCTAssertTrue(app.staticTexts["La capture s’est arrêtée sans finalisation. Vérifiez l’audio récupéré."].exists)
        app.buttons["player.toggle"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "player.toggle", "Pause")).firstMatch.waitForExistence(timeout: 5))
        screenshot("06-recuperation-apres-arret")
    }

    func testTranscriptCorrectionVersionsAndExport() {
        app.terminate()
        app.launchEnvironment["TEMBRA_TRANSCRIPT_FIXTURE"] = "1"
        app.launch()
        dismissWelcome()
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session.'")).firstMatch
        wait(session); session.tap()
        app.swipeUp()
        wait(app.buttons["transcript.open"]); app.buttons["transcript.open"].tap()
        wait(app.staticTexts["Le rendez-vous est lundi."])
        screenshot("13-transcription-fictive")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transcript.edit.'")).firstMatch.tap()
        let editor = app.textViews["transcript.editor"]
        wait(editor); editor.tap()
        editor.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        editor.typeText("Le rendez-vous est mardi.")
        app.buttons["Enregistrer"].tap()
        wait(app.staticTexts["Le rendez-vous est mardi."])
        XCTAssertTrue(app.staticTexts["Texte fictif de test"].exists)
        XCTAssertTrue(app.staticTexts["Correction manuelle"].exists)
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Texte fictif de test")).firstMatch.tap()
        wait(app.staticTexts["Le rendez-vous est lundi."])
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Correction manuelle")).firstMatch.tap()
        wait(app.staticTexts["Le rendez-vous est mardi."])
        screenshot("14-correction-versionnee")
        app.terminate(); app.launch(); dismissWelcome()
        wait(session); session.tap(); app.swipeUp()
        app.buttons["transcript.open"].tap()
        wait(app.staticTexts["Le rendez-vous est mardi."])
        app.buttons["transcript.export"].tap()
        let exportAction = app.buttons.matching(NSPredicate(format: "label == 'Exporter' OR label == 'Enregistrer' OR label == 'Save' OR label == 'Export'")).firstMatch
        wait(exportAction, 10)
        screenshot("15-export-texte")
        print("TEMBRA_EXPORT_UI: \(app.debugDescription)")
    }

    /// App Store screenshots in one language, with the demo library (DemoContent).
    /// Skipped unless `scripts/appstore-screenshots.sh` runs it: it passes the language through
    /// TEST_RUNNER_ variables, grants the microphone and sets the status bar.
    func testAppStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["TEMBRA_SCREENSHOTS"] == "1", let language = env["TEMBRA_LANG"], let locale = env["TEMBRA_LOCALE"],
              let searchWord = env["TEMBRA_SEARCH"] else { throw XCTSkip("Captures App Store : lancer scripts/appstore-screenshots.sh") }
        app.terminate()
        app.launchEnvironment["TEMBRA_DEMO"] = "1"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()
        let sessions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session.'"))
        wait(sessions.element(boundBy: 4), 15)
        screenshot("01-library")

        sessions.firstMatch.tap()
        wait(app.buttons["player.toggle"])
        app.swipeUp()
        wait(app.buttons["transcript.open"]); app.buttons["transcript.open"].tap()
        let assign = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'transcript.assign.'"))
        wait(assign.firstMatch)
        screenshot("04-transcript")
        assign.element(boundBy: 1).tap()
        sleep(1)
        screenshot("05-voices")

        app.terminate(); app.launch()
        wait(app.buttons["capture.start"], 15)
        app.buttons["capture.start"].tap()
        wait(app.buttons["capture.stop"], 15)
        // The timer label is not identified: give it time to show a plausible duration.
        sleep(14)
        screenshot("02-recording")
        app.buttons["capture.stop"].tap()
        wait(app.buttons["capture.start"], 15)

        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        wait(search); search.tap()
        search.typeText(searchWord + "\n")
        sleep(1)
        screenshot("06-search")

        // Last, as the lock then applies: the script enrolls a face and keeps approving it.
        app.terminate(); app.launch()
        wait(sessions.firstMatch, 15)
        app.buttons["settings.open"].tap()
        let lock = app.switches.firstMatch
        wait(lock); lock.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        sleep(5)
        screenshot("07-settings")
    }
}
