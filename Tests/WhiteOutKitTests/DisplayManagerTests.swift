import XCTest
import CoreGraphics
@testable import WhiteOutKit

final class MockDisplayService: DisplayServiceProtocol {
    var activeDisplays: [CGDirectDisplayID] = [1]
    var setDisplayTables: [CGDirectDisplayID: (capacity: UInt32, red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue])] = [:]
    var getDisplayTables: [CGDirectDisplayID: (red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue])] = [
        1: (
            red: Array(repeating: 0.0, count: 256),
            green: Array(repeating: 0.0, count: 256),
            blue: Array(repeating: 0.0, count: 256)
        )
    ]
    var coupleSetToGetTables = false
    
    init() {
        for i in 0..<256 {
            let val = CGGammaValue(i) / 255.0
            getDisplayTables[1]!.red[i] = val
            getDisplayTables[1]!.green[i] = val
            getDisplayTables[1]!.blue[i] = val
        }
    }

    func getActiveDisplayList(_ maxDisplays: UInt32, _ activeDisplays: UnsafeMutablePointer<CGDirectDisplayID>?, _ displayCount: UnsafeMutablePointer<UInt32>?) -> CGError {
        if let displayCount = displayCount {
            displayCount.pointee = UInt32(self.activeDisplays.count)
        }
        if let activeDisplays = activeDisplays {
            for i in 0..<min(Int(maxDisplays), self.activeDisplays.count) {
                activeDisplays[i] = self.activeDisplays[i]
            }
        }
        return .success
    }
    
    func getDisplayTransferByTable(_ display: CGDirectDisplayID, _ capacity: UInt32, _ redTable: UnsafeMutablePointer<CGGammaValue>?, _ greenTable: UnsafeMutablePointer<CGGammaValue>?, _ blueTable: UnsafeMutablePointer<CGGammaValue>?, _ sampleCount: UnsafeMutablePointer<UInt32>?) -> CGError {
        if let sampleCount = sampleCount {
            sampleCount.pointee = 256
        }
        if let table = getDisplayTables[display] {
            if let r = redTable { r.initialize(from: table.red, count: 256) }
            if let g = greenTable { g.initialize(from: table.green, count: 256) }
            if let b = blueTable { b.initialize(from: table.blue, count: 256) }
        }
        return .success
    }
    
    func setDisplayTransferByTable(_ display: CGDirectDisplayID, _ capacity: UInt32, _ redTable: UnsafePointer<CGGammaValue>?, _ greenTable: UnsafePointer<CGGammaValue>?, _ blueTable: UnsafePointer<CGGammaValue>?) -> CGError {
        let rBuffer = redTable != nil ? Array(UnsafeBufferPointer(start: redTable, count: Int(capacity))) : []
        let gBuffer = greenTable != nil ? Array(UnsafeBufferPointer(start: greenTable, count: Int(capacity))) : []
        let bBuffer = blueTable != nil ? Array(UnsafeBufferPointer(start: blueTable, count: Int(capacity))) : []
        setDisplayTables[display] = (capacity: capacity, red: rBuffer, green: gBuffer, blue: bBuffer)
        if coupleSetToGetTables {
            getDisplayTables[display] = (red: rBuffer, green: gBuffer, blue: bBuffer)
        }
        return .success
    }

    var mockDisplayNames: [CGDirectDisplayID: String] = [:]
    func getDisplayName(_ displayID: CGDirectDisplayID) -> String? {
        return mockDisplayNames[displayID]
    }

    var restoreColorSyncSettingsCalled = false
    var restoreColorSyncCallCount = 0

    func restoreColorSyncSettings() {
        restoreColorSyncSettingsCalled = true
        restoreColorSyncCallCount += 1
    }
}

final class MockClockTimer: ClockTimer {
    var isInvalidated = false
    func invalidate() {
        isInvalidated = true
    }
}

final class MockClockService: ClockServiceProtocol {
    var mockedDate = Date()
    var scheduledTimerInterval: TimeInterval?
    var scheduledTimerBlock: (() -> Void)?
    var timersByInterval: [TimeInterval: () -> Void] = [:]
    
    func currentDate() -> Date {
        return mockedDate
    }
    
    func scheduleRepeatingTimer(interval: TimeInterval, block: @escaping () -> Void) -> ClockTimer {
        scheduledTimerInterval = interval
        scheduledTimerBlock = block
        timersByInterval[interval] = block
        return MockClockTimer()
    }
}

final class MockWorkspaceSubscription: WorkspaceSubscription {
    var isUnsubscribed = false
    func unsubscribe() {
        isUnsubscribed = true
    }
}

final class MockWorkspaceService: WorkspaceServiceProtocol {
    var appIcons: [String: NSImage] = [:]
    var activeAppHandler: ((String, String) -> Void)?
    
    func getAppIcon(bundleIdentifier: String) -> NSImage? {
        return appIcons[bundleIdentifier]
    }
    
    func observeActiveApplication(handler: @escaping () -> Void) -> WorkspaceSubscription {
        return MockWorkspaceSubscription()
    }
    
    func observeActiveApplication(handler: @escaping (String, String) -> Void) -> WorkspaceSubscription {
        activeAppHandler = handler
        return MockWorkspaceSubscription()
    }
}

final class MockSystemDisplayEventSubscription: SystemDisplayEventSubscription {
    var isUnsubscribed = false
    func unsubscribe() {
        isUnsubscribed = true
    }
}

final class MockSystemDisplayEventService: SystemDisplayEventServiceProtocol {
    var eventHandler: (() -> Void)?
    
    func observeSystemDisplayEvents(handler: @escaping () -> Void) -> SystemDisplayEventSubscription {
        eventHandler = handler
        return MockSystemDisplayEventSubscription()
    }
    
    func triggerDisplayEvent() {
        eventHandler?()
    }
}

final class MockAppService: AppServiceProtocol {
    var isRegisteredForLaunchAtLogin: Bool = false
    
    func registerForLaunchAtLogin() throws {
        isRegisteredForLaunchAtLogin = true
    }
    
    func unregisterForLaunchAtLogin() throws {
        isRegisteredForLaunchAtLogin = false
    }
}

final class MockShortcutService: ShortcutServiceProtocol {
    var onTrigger: (() -> Void)?
    var registeredShortcut: KeyShortcut?
    
    func register(_ shortcut: KeyShortcut) {
        registeredShortcut = shortcut
    }
    
    func unregister() {
        registeredShortcut = nil
    }
}

final class DisplayManagerTests: XCTestCase {
    var displayService: MockDisplayService!
    var clockService: MockClockService!
    var workspaceService: MockWorkspaceService!
    var appService: MockAppService!
    var shortcutService: MockShortcutService!
    var systemEventService: MockSystemDisplayEventService!
    var dm: DisplayManager!
    
    override func setUp() {
        super.setUp()
        displayService = MockDisplayService()
        clockService = MockClockService()
        workspaceService = MockWorkspaceService()
        appService = MockAppService()
        shortcutService = MockShortcutService()
        systemEventService = MockSystemDisplayEventService()
        
        let keys = [
            "whitePointReduction",
            "whitePointEnabled",
            "curveExponent",
            "isShortcutEnabled",
            "globalShortcut",
            "language",
            "launchAtLogin",
            "selectedDisplayID",
            "displaySettings",
            "appRules",
            "timeRules"
        ]
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        
        dm = DisplayManager(
            displayService: displayService,
            clockService: clockService,
            workspaceService: workspaceService,
            appService: appService,
            shortcutService: shortcutService,
            systemEventService: systemEventService
        )
        dm.isAnimationEnabled = false
    }
    
    override func tearDown() {
        dm = nil
        displayService = nil
        clockService = nil
        workspaceService = nil
        appService = nil
        shortcutService = nil
        systemEventService = nil
        super.tearDown()
    }
    
    func testInitializationAndDefaultState() {
        XCTAssertNotNil(dm)
        XCTAssertEqual(displayService.setDisplayTables.count, 0, "No tables should be set initially because it's disabled by default")
    }
    
    func testApplyReductionWhenEnabled() {
        dm.isEnabled = true
        dm.reduction = 0.1
        dm.applyReduction()
        
        XCTAssertEqual(displayService.setDisplayTables.count, 1)
        if let table = displayService.setDisplayTables[1] {
            XCTAssertLessThan(table.red.last!, 1.0)
            XCTAssertLessThan(table.green.last!, 1.0)
            XCTAssertLessThan(table.blue.last!, 1.0)
        }
    }
    
    func testAppRuleTriggersOnFocus() {
        let rule = AppRule(bundleIdentifier: "com.apple.Safari", appName: "Safari", reduction: 0.2, curveExponent: 4.0, isEnabled: true)
        dm.appRules = [rule]
        
        workspaceService.activeAppHandler?("com.apple.Safari", "Safari")
        
        XCTAssertEqual(dm.activeRuleAppName, "Safari")
        XCTAssertEqual(dm.reduction, 0.2)
        XCTAssertEqual(dm.isEnabled, true)
    }

    func testShortcutTriggerTogglesEnabledState() {
        dm.isEnabled = false
        dm.isShortcutEnabled = true
        
        shortcutService.onTrigger?()
        
        XCTAssertTrue(dm.isEnabled)
    }

    func testGammaAdjustmentsAndExponents() {
        // Verify at 0% reduction, applied table matches original (linear / unchanged)
        dm.isEnabled = true
        dm.reduction = 0.0
        dm.applyReduction()
        
        XCTAssertEqual(displayService.setDisplayTables[1]?.red.last, 1.0)
        XCTAssertEqual(displayService.setDisplayTables[1]?.red[128], 128.0 / 255.0)
        
        // Verify that at 10% reduction, maximum whitepoint value (index 255) is scaled down to 1.0 - 0.1 * 0.3 = 0.97 of original
        dm.reduction = 0.1
        dm.applyReduction()
        XCTAssertNotNil(displayService.setDisplayTables[1])
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(table.red.last!, 0.97, accuracy: 0.0001)
        }
        
        // Verify that at 30% reduction, maximum whitepoint value (index 255) is scaled down to 1.0 - 0.3 * 0.3 = 0.91 of original
        dm.reduction = 0.3
        dm.applyReduction()
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(table.red.last!, 0.91, accuracy: 0.0001)
        }
        
        // Verify for exponents 2.5, 4.0, and 6.0, intermediate values are computed exactly as defined by the formula
        let exponents = [2.5, 4.0, 6.0]
        let reduction = 0.3
        let maxOutput = 1.0 - reduction * 0.3
        let index = 128
        let t = Double(index) / 255.0
        
        for exp in exponents {
            dm.reduction = reduction
            dm.curveExponent = exp
            dm.applyReduction()
            
            if let table = displayService.setDisplayTables[1] {
                let sf = 1.0 - pow(t, exp) * (1.0 - maxOutput)
                let expectedValue = t * sf
                XCTAssertEqual(Double(table.red[index]), expectedValue, accuracy: 0.001)
            }
        }
    }

    func testAppSpecificAutomationFocusChange() {
        // Set up default user settings
        dm.selectedDisplayID = "all"
        dm.isEnabled = true
        dm.reduction = 0.1
        dm.curveExponent = 2.5
        
        // Verify default settings applied
        XCTAssertEqual(dm.reduction, 0.1)
        XCTAssertEqual(dm.curveExponent, 2.5)
        XCTAssertTrue(dm.isEnabled)
        
        // Set up app rule
        let rule = AppRule(bundleIdentifier: "com.apple.Safari", appName: "Safari", reduction: 0.2, curveExponent: 4.0, isEnabled: true)
        dm.appRules = [rule]
        
        // Simulate activating Safari
        workspaceService.activeAppHandler?("com.apple.Safari", "Safari")
        
        // Verify Safari rule settings are active on the manager
        XCTAssertEqual(dm.reduction, 0.2)
        XCTAssertEqual(dm.curveExponent, 4.0)
        XCTAssertTrue(dm.isEnabled)
        XCTAssertEqual(dm.activeRuleAppName, "Safari")
        
        // Adjust slider while app rule is active
        dm.reduction = 0.28
        XCTAssertEqual(dm.appRules[0].reduction, 0.28)
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(table.red[255]), 1.0 - 0.28 * 0.3, accuracy: 0.001)
        }
        
        // Simulate activating Finder (no rules)
        workspaceService.activeAppHandler?("com.apple.finder", "Finder")
        
        // Verify active app rule is cleared and restored to default user settings
        XCTAssertNil(dm.activeRuleAppName)
        XCTAssertEqual(dm.reduction, 0.1)
        XCTAssertEqual(dm.curveExponent, 2.5)
        XCTAssertTrue(dm.isEnabled)
    }

    private func createMockDate(hour: Int, minute: Int) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 6
        components.day = 30
        components.hour = hour
        components.minute = minute
        components.second = 0
        return Calendar.current.date(from: components)!
    }

    func testTimeBasedAutomationMidnightCrossing() {
        // Set up default user settings
        dm.selectedDisplayID = "all"
        dm.isEnabled = true
        dm.reduction = 0.1
        dm.curveExponent = 2.5
        
        // Add a time-based automation rule that crosses midnight
        let rule = TimeRule(startHour: 23, startMinute: 0, endHour: 6, endMinute: 0, reduction: 0.15, isEnabled: true)
        dm.timeRules = [rule]
        
        // 1. Set mock clock time to 22:59
        clockService.mockedDate = createMockDate(hour: 22, minute: 59)
        dm.evaluateTimeRules()
        // Verify rule is not active and reduction is user default
        XCTAssertNil(dm.activeTimeRuleId)
        XCTAssertEqual(dm.reduction, 0.1)
        
        // 2. Set mock clock time to 23:00
        clockService.mockedDate = createMockDate(hour: 23, minute: 00)
        dm.evaluateTimeRules()
        // Verify rule is active and reduction is 0.15
        XCTAssertEqual(dm.activeTimeRuleId, rule.id)
        XCTAssertEqual(dm.reduction, 0.15)
        
        // 3. Set mock clock time to 02:00
        clockService.mockedDate = createMockDate(hour: 2, minute: 0)
        dm.evaluateTimeRules()
        XCTAssertEqual(dm.activeTimeRuleId, rule.id)
        XCTAssertEqual(dm.reduction, 0.15)
        if let applied = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(applied.red[255]), 1.0 - 0.15 * 0.3, accuracy: 0.001)
        }
        
        // 3a. Verify slider adjustment updates both rule and actual display brightness
        dm.reduction = 0.25
        XCTAssertEqual(dm.timeRules[0].reduction, 0.25)
        if let applied = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(applied.red[255]), 1.0 - 0.25 * 0.3, accuracy: 0.001)
        }
        
        // 3b. Verify direct time rule reduction change syncs slider and display brightness
        dm.timeRules[0].reduction = 0.20
        XCTAssertEqual(dm.reduction, 0.20)
        if let applied = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(applied.red[255]), 1.0 - 0.20 * 0.3, accuracy: 0.001)
        }
        
        // 4. Set mock clock time to 05:59
        clockService.mockedDate = createMockDate(hour: 5, minute: 59)
        dm.evaluateTimeRules()
        XCTAssertEqual(dm.activeTimeRuleId, rule.id)
        XCTAssertEqual(dm.reduction, 0.20)
        
        // 5. Set mock clock time to 06:00
        clockService.mockedDate = createMockDate(hour: 6, minute: 0)
        dm.evaluateTimeRules()
        // Verify rule is not active and reduction is restored to default
        XCTAssertNil(dm.activeTimeRuleId)
        XCTAssertEqual(dm.reduction, 0.1)
    }

    func testDistortionRecoveryGuard() {
        // Create a fresh MockDisplayService with a distorted table
        let distortedService = MockDisplayService()
        var rDistorted = [CGGammaValue](repeating: 0, count: 256)
        var gDistorted = [CGGammaValue](repeating: 0, count: 256)
        var bDistorted = [CGGammaValue](repeating: 0, count: 256)
        for i in 0..<256 {
            let val = (CGGammaValue(i) / 255.0) * 0.85
            rDistorted[i] = val
            gDistorted[i] = val
            bDistorted[i] = val
        }
        distortedService.getDisplayTables[1] = (red: rDistorted, green: gDistorted, blue: bDistorted)
        
        // Initialize a new DisplayManager with the distorted service
        let testDM = DisplayManager(
            displayService: distortedService,
            clockService: clockService,
            workspaceService: workspaceService,
            appService: appService,
            shortcutService: shortcutService
        )
        
        // Apply reduction with 0% (or disable) to trigger restoration of the cached "original" table
        testDM.isEnabled = true
        testDM.reduction = 0.0
        testDM.applyReduction()
        
        // Verify that the restored table is linear (1.0 at index 255) rather than the distorted table (0.85 at index 255)
        XCTAssertNotNil(distortedService.setDisplayTables[1])
        if let table = distortedService.setDisplayTables[1] {
            XCTAssertEqual(table.red.last!, 1.0, accuracy: 0.0001)
            XCTAssertEqual(table.red[128], 128.0 / 255.0, accuracy: 0.0001)
        }
    }

    func testHotkeyRegistryStateToggling() {
        // Set shortcut, isShortcutEnabled = false initially
        dm.isShortcutEnabled = false
        dm.shortcut = KeyShortcut(keyCode: 49, carbonModifiers: 0) // Space with no modifiers
        shortcutService.registeredShortcut = nil // Reset mock registered shortcut

        // Test that when global shortcut is enabled, shortcutService.register is called
        dm.isShortcutEnabled = true
        XCTAssertEqual(shortcutService.registeredShortcut, dm.shortcut)

        // Test that calling shortcutService.onTrigger?() toggles isEnabled correctly (from true to false, and false to true)
        dm.isEnabled = true
        shortcutService.onTrigger?()
        XCTAssertFalse(dm.isEnabled)

        shortcutService.onTrigger?()
        XCTAssertTrue(dm.isEnabled)
        
        // Also verify that if isShortcutEnabled is false, onTrigger?() does not toggle isEnabled
        dm.isShortcutEnabled = false
        dm.isEnabled = true
        shortcutService.onTrigger?()
        XCTAssertTrue(dm.isEnabled) // remains true
    }

    @MainActor
    func testStatusBarControllerInitializationAndUpdates() {
        let sc = StatusBarController(displayManager: dm, updateChecker: UpdateChecker(autoStart: false))
        XCTAssertNotNil(sc.statusItem)
        XCTAssertNotNil(sc.popover)
        XCTAssertEqual(sc.popover.behavior, .transient)
        XCTAssertEqual(sc.statusItem.autosaveName, "WhiteOut")
        
        // Initial state
        sc.updateButton()
        XCTAssertEqual(sc.statusItem.button?.title, "")
        
        // When enabled with reduction
        dm.isEnabled = true
        dm.reduction = 0.2
        sc.updateButton()
        XCTAssertEqual(sc.statusItem.button?.title, " 6%")
    }

    func testContinuousTransitionAnimation() {
        dm.isAnimationEnabled = true
        dm.isEnabled = true
        dm.reduction = 0.2
        
        let initialDate = Date()
        clockService.mockedDate = initialDate
        dm.applyReduction(animated: true)

        XCTAssertNotNil(clockService.scheduledTimerBlock, "Animation timer should be scheduled")

        // Advance by 0.08s (approx halfway through ease-out)
        clockService.mockedDate = initialDate.addingTimeInterval(0.08)
        clockService.scheduledTimerBlock?()

        // Verify intermediate gamma was applied
        XCTAssertEqual(displayService.setDisplayTables.count, 1)
        if let table = displayService.setDisplayTables[1] {
            let lastVal = table.red.last!
            // Full reduction maxOutput = 1.0 - 0.2 * 0.3 = 0.94.
            // Halfway through transition, it should be between 0.94 and 1.0
            XCTAssertLessThan(lastVal, 1.0)
            XCTAssertGreaterThan(lastVal, 0.94)
        }

        // Advance past duration (0.25s)
        clockService.mockedDate = initialDate.addingTimeInterval(0.25)
        clockService.scheduledTimerBlock?()

        // Verify final reduction is reached (0.94)
        if let table = displayService.setDisplayTables[1] {
            let lastVal = table.red.last!
            XCTAssertEqual(Double(lastVal), 0.94, accuracy: 0.001)
        }
    }

    func testContinuousTransitionToggleOff() {
        dm.isAnimationEnabled = true
        dm.isEnabled = true
        dm.reduction = 0.2
        
        let initialDate = Date()
        clockService.mockedDate = initialDate
        dm.applyReduction(animated: true)

        // Advance past duration to complete enabling
        clockService.mockedDate = initialDate.addingTimeInterval(0.25)
        clockService.scheduledTimerBlock?()

        // Verify enabled state reached (0.94)
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(table.red.last!), 0.94, accuracy: 0.001)
        }

        // Now turn OFF via setEnabled(false)
        let toggleOffDate = initialDate.addingTimeInterval(1.0)
        clockService.mockedDate = toggleOffDate
        dm.setEnabled(false)

        XCTAssertNotNil(clockService.scheduledTimerBlock, "Animation timer should be scheduled when disabling")

        // Advance halfway through fade-out (0.08s)
        clockService.mockedDate = toggleOffDate.addingTimeInterval(0.08)
        clockService.scheduledTimerBlock?()

        // Intermediate gamma should be between 0.94 and 1.0
        if let table = displayService.setDisplayTables[1] {
            let lastVal = table.red.last!
            print("Halfway fade-out red.last = \(lastVal)")
            XCTAssertGreaterThan(lastVal, 0.94)
            XCTAssertLessThan(lastVal, 1.0)
        }

        // Advance to full completion (0.25s)
        clockService.mockedDate = toggleOffDate.addingTimeInterval(0.25)
        clockService.scheduledTimerBlock?()

        // Final restored gamma should be 1.0
        if let table = displayService.setDisplayTables[1] {
            let lastVal = table.red.last!
            print("Completed fade-out red.last = \(lastVal)")
            XCTAssertEqual(Double(lastVal), 1.0, accuracy: 0.001)
        }
    }

    func testContinuousTransitionInterruption() {
        dm.isAnimationEnabled = true
        dm.isEnabled = true
        dm.reduction = 0.1

        let initialDate = Date()
        clockService.mockedDate = initialDate
        dm.applyReduction(animated: true)

        // Advance by 0.05s
        clockService.mockedDate = initialDate.addingTimeInterval(0.05)
        clockService.scheduledTimerBlock?()

        // Interrupt with new target 0.3
        dm.reduction = 0.3
        let interruptDate = initialDate.addingTimeInterval(0.05)
        clockService.mockedDate = interruptDate
        dm.applyReduction(animated: true)

        // Advance to full completion of new transition
        clockService.mockedDate = interruptDate.addingTimeInterval(0.35)
        clockService.scheduledTimerBlock?()

        // Verify final reduction reaches 0.3 target (maxOutput = 1.0 - 0.3 * 0.3 = 0.91)
        if let table = displayService.setDisplayTables[1] {
            let lastVal = table.red.last!
            XCTAssertEqual(Double(lastVal), 0.91, accuracy: 0.001)
        }
    }

    func testAppLanguageAndLocalization() {
        XCTAssertEqual(AppLanguage.allCases.count, 6)

        // Test dm.appLanguage bridging
        dm.appLanguage = .ja
        XCTAssertEqual(dm.language, "ja")
        XCTAssertEqual(dm.appLanguage, .ja)

        dm.appLanguage = .zhHans
        XCTAssertEqual(dm.language, "zh-Hans")
        XCTAssertEqual(dm.appLanguage, .zhHans)

        dm.appLanguage = .zhHant
        XCTAssertEqual(dm.language, "zh-Hant")
        XCTAssertEqual(dm.appLanguage, .zhHant)

        dm.appLanguage = .de
        XCTAssertEqual(dm.language, "de")
        XCTAssertEqual(dm.appLanguage, .de)

        dm.appLanguage = .ko
        XCTAssertEqual(dm.language, "ko")
        XCTAssertEqual(dm.appLanguage, .ko)

        dm.appLanguage = .en
        XCTAssertEqual(dm.language, "en")
        XCTAssertEqual(dm.appLanguage, .en)

        // Test LocalizedStrings returns non-empty strings for all languages
        for lang in AppLanguage.allCases {
            XCTAssertFalse(LocalizedStrings.title(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.activeStatus(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.inactiveStatus(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.reductionLabel(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.liveCurveTitle(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.displayLabel(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.allDisplays(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.curveGeneral(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.curveDocs(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.curveHighlights(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.quitLabel(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.manualCheckHelp(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.shortcutRecordPrompt(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.shortcutRecording(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.externalDisplay(lang: lang).isEmpty)
            XCTAssertFalse(LocalizedStrings.builtInDisplay(lang: lang).isEmpty)
        }

        // Test backward-compatibility bridge
        XCTAssertEqual(LocalizedStrings.activeStatus(isEN: true), LocalizedStrings.activeStatus(lang: .en))
        XCTAssertEqual(LocalizedStrings.activeStatus(isEN: false), LocalizedStrings.activeStatus(lang: .ko))
        XCTAssertEqual(LocalizedStrings.shortcutRecordPrompt(isEN: true), LocalizedStrings.shortcutRecordPrompt(lang: .en))
        XCTAssertEqual(LocalizedStrings.shortcutRecordPrompt(isEN: false), LocalizedStrings.shortcutRecordPrompt(lang: .ko))
        XCTAssertEqual(LocalizedStrings.shortcutRecording(isEN: true), LocalizedStrings.shortcutRecording(lang: .en))
        XCTAssertEqual(LocalizedStrings.shortcutRecording(isEN: false), LocalizedStrings.shortcutRecording(lang: .ko))
        XCTAssertEqual(LocalizedStrings.externalDisplay(isEN: true), LocalizedStrings.externalDisplay(lang: .en))
        XCTAssertEqual(LocalizedStrings.externalDisplay(isEN: false), LocalizedStrings.externalDisplay(lang: .ko))
        XCTAssertEqual(LocalizedStrings.builtInDisplay(isEN: true), LocalizedStrings.builtInDisplay(lang: .en))
        XCTAssertEqual(LocalizedStrings.builtInDisplay(isEN: false), LocalizedStrings.builtInDisplay(lang: .ko))
    }

    func testDisplayNameResolutionAndDisambiguation() {
        displayService.mockDisplayNames[1] = "Built-in Retina Display"
        displayService.mockDisplayNames[2] = "DELL U2720Q"
        displayService.mockDisplayNames[3] = "DELL U2720Q" // Identical model
        displayService.activeDisplays = [1, 2, 3]

        // Test single resolution
        XCTAssertEqual(dm.getDisplayName(1), "Built-in Retina Display")
        XCTAssertEqual(dm.getDisplayName(2), "DELL U2720Q")
        
        // Test fallback when service returns nil
        dm.appLanguage = .en
        XCTAssertEqual(dm.getDisplayName(999), "External Display (999)")
        dm.appLanguage = .ko
        XCTAssertEqual(dm.getDisplayName(999), "외장 디스플레이 (999)")

        // Test activeDisplaySettings duplicate disambiguation
        dm.displaySettings["1"] = DisplaySetting(displayID: 1, name: "Built-in Retina Display", reduction: 0.1, curveExponent: 2.5, isEnabled: true)
        dm.displaySettings["2"] = DisplaySetting(displayID: 2, name: "DELL U2720Q", reduction: 0.1, curveExponent: 2.5, isEnabled: true)
        dm.displaySettings["3"] = DisplaySetting(displayID: 3, name: "DELL U2720Q", reduction: 0.1, curveExponent: 2.5, isEnabled: true)

        let active = dm.activeDisplaySettings
        XCTAssertEqual(active.count, 1) // Default originalTables only has 1

        // When all 3 are in originalTables
        displayService.getDisplayTables[2] = displayService.getDisplayTables[1]
        displayService.getDisplayTables[3] = displayService.getDisplayTables[1]

        // Trigger configuration refresh via systemEventService
        systemEventService.triggerDisplayEvent()

        let updatedActive = dm.activeDisplaySettings
        XCTAssertEqual(updatedActive.count, 3)
        XCTAssertEqual(updatedActive[0].name, "Built-in Retina Display")
        XCTAssertEqual(updatedActive[1].name, "DELL U2720Q (1)")
        XCTAssertEqual(updatedActive[2].name, "DELL U2720Q (2)")
    }

    @MainActor
    func testWindowPositionStabilizer() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 310, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.orderFront(nil)
        XCTAssertTrue(window.isVisible)
        
        let stabilizer = WindowPositionStabilizer.shared
        stabilizer.attach(to: window)
        
        // When AppKit attempts to shift the window from (100, 200) to (86, 197) due to menu bar icon resizing:
        let clampedOrigin = stabilizer.shouldLock(window: window, newOrigin: NSPoint(x: 86, y: 197))
        // Origin X and Y must remain locked at (100, 200)
        XCTAssertEqual(clampedOrigin.x, 100)
        XCTAssertEqual(clampedOrigin.y, 200)
        
        // When lock is released (window closes):
        stabilizer.releaseLock()
        // Next opening origin is accepted:
        let newOrigin = stabilizer.shouldLock(window: window, newOrigin: NSPoint(x: 86, y: 197))
        XCTAssertEqual(newOrigin.x, 86)
        XCTAssertEqual(newOrigin.y, 197)
    }

    @MainActor
    func testStatusBarControllerLengthLockingDuringPopover() {
        let updateChecker = UpdateChecker(autoStart: false)
        let controller = StatusBarController(displayManager: dm, updateChecker: updateChecker)
        
        // Enable with 20%
        dm.isEnabled = true
        dm.reduction = 20.0 / 30.0
        controller.updateButton()
        
        guard let button = controller.statusItem.button else {
            XCTFail("StatusBar button not found")
            return
        }
        button.frame = NSRect(x: 0, y: 0, width: 65, height: 24)
        
        // Open popover
        controller.showPopover(button)
        XCTAssertEqual(controller.statusItem.length, 65)
        
        // Toggle Off while popover is open
        dm.isEnabled = false
        controller.updateButton()
        
        // Length must remain locked at 65 while popover is shown
        XCTAssertEqual(controller.statusItem.length, 65)
        // Title text should be transparent placeholder to keep icon in place
        XCTAssertTrue(button.attributedTitle.string.contains("20%"))
        
        // Close popover
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        // Length should be restored to variable length
        XCTAssertEqual(controller.statusItem.length, NSStatusItem.variableLength)
        // Title should be cleared when popover is closed and disabled
        XCTAssertEqual(button.title, "")
    }

    @MainActor
    func testStatusBarControllerPopoverToggle() {
        let updateChecker = UpdateChecker(autoStart: false)
        let controller = StatusBarController(displayManager: dm, updateChecker: updateChecker)

        let testWindow = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        testWindow.orderFront(nil)

        let testButton = NSStatusBarButton(frame: NSRect(x: 10, y: 10, width: 50, height: 24))
        testWindow.contentView?.addSubview(testButton)

        // Initial state: popover is not shown
        XCTAssertFalse(controller.popover.isShown)

        // 1. First click: opens popover
        controller.togglePopover(testButton)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(controller.popover.isShown)

        // 2. Second click while open: closes popover
        controller.togglePopover(testButton)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(controller.popover.isShown)

        // 3. Transient dismissal simulation:
        // Wait for debounce window (> 0.25s) before reopening
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.26))
        controller.togglePopover(testButton)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(controller.popover.isShown)

        // Button click causes popover to close via notification
        controller.popoverWillClose(Notification(name: NSPopover.willCloseNotification))
        controller.popover.close()
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))

        // Button mouseUp follows immediately (within 0.25s debounce window)
        controller.togglePopover(testButton)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        // Must stay closed (not reopen)
        XCTAssertFalse(controller.popover.isShown)
    }

    func testNightShiftWarmthPreservedAndNotTreatedAsDistorted() {
        let nightShiftService = MockDisplayService()
        var rNight = [CGGammaValue](repeating: 0, count: 256)
        var gNight = [CGGammaValue](repeating: 0, count: 256)
        var bNight = [CGGammaValue](repeating: 0, count: 256)
        for i in 0..<256 {
            let t = CGGammaValue(i) / 255.0
            rNight[i] = t * 1.0
            gNight[i] = t * 0.85
            bNight[i] = t * 0.65
        }
        nightShiftService.getDisplayTables[1] = (red: rNight, green: gNight, blue: bNight)

        let testDM = DisplayManager(
            displayService: nightShiftService,
            clockService: clockService,
            workspaceService: workspaceService,
            appService: appService,
            shortcutService: shortcutService,
            systemEventService: systemEventService
        )
        testDM.isAnimationEnabled = false
        testDM.isEnabled = true
        testDM.reduction = 0.2 // 6% whitepoint reduction (maxOutput = 0.94)
        testDM.applyReduction()

        XCTAssertNotNil(nightShiftService.setDisplayTables[1])
        if let table = nightShiftService.setDisplayTables[1] {
            let rLast = Double(table.red.last!)
            let gLast = Double(table.green.last!)
            let bLast = Double(table.blue.last!)

            // Red channel should be reduced by maxOutput (~0.94)
            XCTAssertEqual(rLast, 1.0 * (1.0 - 0.2 * 0.3), accuracy: 0.005)
            // Green channel should be 0.85 * 0.94 (~0.799)
            XCTAssertEqual(gLast, 0.85 * (1.0 - 0.2 * 0.3), accuracy: 0.005)
            // Blue channel should be 0.65 * 0.94 (~0.611)
            XCTAssertEqual(bLast, 0.65 * (1.0 - 0.2 * 0.3), accuracy: 0.005)

            // Warmth ratio must be strictly preserved
            let ratio = bLast / rLast
            XCTAssertEqual(ratio, 0.65, accuracy: 0.01)
        }
    }

    func testSystemDisplayEventRestoresReductionOnSystemReset() {
        dm.isEnabled = true
        dm.reduction = 0.2
        dm.applyReduction()

        // Verify initial reduction is applied
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(table.red.last!), 1.0 - 0.2 * 0.3, accuracy: 0.005)
        }

        // Simulate macOS or Night Shift resetting the hardware table to 1.0
        let rReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        let gReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        let bReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        displayService.getDisplayTables[1] = (red: rReset, green: gReset, blue: bReset)

        // Trigger system event (e.g. Night Shift notification, Wake from sleep)
        systemEventService.triggerDisplayEvent()

        // Reduction must be immediately re-applied to the display
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(table.red.last!), 1.0 - 0.2 * 0.3, accuracy: 0.005)
        }
    }

    func testHardwareWatchdogRestoresReductionOnExternalGammaReset() {
        dm.isEnabled = true
        dm.reduction = 0.2
        dm.applyReduction()

        // Simulate external gamma reset to 1.0 without sending a notification
        let rReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        let gReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        let bReset = (0..<256).map { CGGammaValue($0) / 255.0 }
        displayService.getDisplayTables[1] = (red: rReset, green: gReset, blue: bReset)

        // Verify watchdog timer is registered
        let watchdogBlock = clockService.timersByInterval[2.0]
        XCTAssertNotNil(watchdogBlock, "Hardware watchdog timer should be registered at 2.0s")

        // Trigger watchdog block
        watchdogBlock?()

        // Reduction must be automatically recovered by the watchdog
        if let table = displayService.setDisplayTables[1] {
            XCTAssertEqual(Double(table.red.last!), 1.0 - 0.2 * 0.3, accuracy: 0.005)
        }
    }

    func testNightShiftActivePreservesWarmthOnNeutralTable() {
        dm.isAnimationEnabled = false
        dm.isEnabled = true
        dm.reduction = 10.0 / 30.0 // 10% whiteout reduction, maxOutput = 0.90
        dm.applyReduction()

        XCTAssertNotNil(displayService.setDisplayTables[1])
        if let table = displayService.setDisplayTables[1] {
            let rLast = Double(table.red.last!)
            let gLast = Double(table.green.last!)
            let bLast = Double(table.blue.last!)

            // Red, Green, Blue should all scale cleanly by maxOutput (0.90) without artificial tint distortion
            XCTAssertEqual(rLast, 0.90, accuracy: 0.005)
            XCTAssertEqual(gLast, 0.90, accuracy: 0.005)
            XCTAssertEqual(bLast, 0.90, accuracy: 0.005)
        }

        // When reduction is disabled, ColorSync should be restored
        dm.isEnabled = false
        dm.applyReduction()
        XCTAssertTrue(displayService.restoreColorSyncSettingsCalled)
    }

    func testMultiMonitorPerDisplayOffDoesNotTriggerGlobalColorSyncReset() {
        let multiDisplayService = MockDisplayService()
        multiDisplayService.activeDisplays = [1, 2]
        multiDisplayService.getDisplayTables[2] = multiDisplayService.getDisplayTables[1]
        multiDisplayService.mockDisplayNames[1] = "Built-in Display"
        multiDisplayService.mockDisplayNames[2] = "External Monitor"

        let multiDM = DisplayManager(
            displayService: multiDisplayService,
            clockService: clockService,
            workspaceService: workspaceService,
            appService: appService,
            shortcutService: shortcutService,
            systemEventService: systemEventService
        )
        multiDM.isAnimationEnabled = false

        // Enable Monitor 1 at 20% and disable Monitor 2
        multiDM.selectedDisplayID = "1"
        multiDM.isEnabled = true
        multiDM.reduction = 20.0 / 30.0 // 20% whitepoint reduction -> maxOutput = 0.80

        multiDM.selectedDisplayID = "2"
        multiDM.isEnabled = false
        multiDM.reduction = 0.0

        multiDisplayService.restoreColorSyncCallCount = 0
        multiDM.applyReduction(animated: false)

        // Monitor 1 must stay reduced (0.80), Monitor 2 at 1.0, and global ColorSync MUST NOT be reset
        XCTAssertEqual(Double(multiDisplayService.setDisplayTables[1]!.red.last!), 0.80, accuracy: 0.005)
        XCTAssertEqual(Double(multiDisplayService.setDisplayTables[2]!.red.last!), 1.0, accuracy: 0.005)
        XCTAssertEqual(multiDisplayService.restoreColorSyncCallCount, 0)

        // Once Monitor 1 is also disabled, all displays are unreduced -> global ColorSync restores cleanly
        multiDM.selectedDisplayID = "1"
        multiDM.isEnabled = false
        XCTAssertEqual(Double(multiDisplayService.setDisplayTables[1]!.red.last!), 1.0, accuracy: 0.005)
        XCTAssertEqual(multiDisplayService.restoreColorSyncCallCount, 1)
    }

    func testPerDisplaySelectionPreservesGlobalSettingsAndKeepsWatchdogActive() {
        let multiDisplayService = MockDisplayService()
        multiDisplayService.activeDisplays = [1, 2]
        multiDisplayService.getDisplayTables[2] = multiDisplayService.getDisplayTables[1]

        // Start with clean global defaults: enabled = true, reduction = 0.5 (15%)
        UserDefaults.standard.removeObject(forKey: "displaySettings")
        UserDefaults.standard.set(true, forKey: "whitePointEnabled")
        UserDefaults.standard.set(0.5, forKey: "whitePointReduction")
        UserDefaults.standard.set(4.0, forKey: "curveExponent")

        let multiDM = DisplayManager(
            displayService: multiDisplayService,
            clockService: clockService,
            workspaceService: workspaceService,
            appService: appService,
            shortcutService: shortcutService,
            systemEventService: systemEventService
        )
        multiDM.isAnimationEnabled = false

        // Select Monitor 2 and disable it individually
        multiDM.selectedDisplayID = "2"
        multiDM.isEnabled = false
        multiDM.reduction = 0.0

        // Global UserDefaults baseline for "all" must remain preserved
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "whitePointEnabled"))
        XCTAssertEqual(UserDefaults.standard.double(forKey: "whitePointReduction"), 0.5, accuracy: 0.0001)

        // Even while picker is viewing disabled Monitor 2, Monitor 1 is still active.
        // Simulate external gamma reset to 1.0 on Monitor 1 and trigger 2.0s hardware watchdog
        let linear = (0..<256).map { CGGammaValue($0) / 255.0 }
        multiDisplayService.getDisplayTables[1] = (red: linear, green: linear, blue: linear)
        clockService.timersByInterval[2.0]?()

        // Watchdog must restore Monitor 1 reduction (~0.85)
        XCTAssertEqual(Double(multiDisplayService.setDisplayTables[1]!.red.last!), 0.85, accuracy: 0.005)

        // Switching back to "all" restores the uncorrupted global baseline
        multiDM.selectedDisplayID = "all"
        XCTAssertTrue(multiDM.isEnabled)
        XCTAssertEqual(multiDM.reduction, 0.5, accuracy: 0.0001)
    }

    func testSystemDisplayEventCapturesFreshBaselineBeforeReapplyingReduction() {
        displayService.coupleSetToGetTables = true
        dm.isAnimationEnabled = false
        dm.isEnabled = true
        dm.reduction = 10.0 / 30.0 // 10% reduction -> maxOutput = 0.90
        dm.applyReduction()

        // Verify hardware currently holds reduced neutral table
        XCTAssertEqual(Double(displayService.getDisplayTables[1]!.red.last!), 0.90, accuracy: 0.005)
        XCTAssertEqual(Double(displayService.getDisplayTables[1]!.blue.last!), 0.90, accuracy: 0.005)

        // Simulate OS / External Night Shift installing a new warm baseline (R=1.0, G=0.88, B=0.70)
        var rNew = [CGGammaValue](repeating: 0, count: 256)
        var gNew = [CGGammaValue](repeating: 0, count: 256)
        var bNew = [CGGammaValue](repeating: 0, count: 256)
        for i in 0..<256 {
            let t = CGGammaValue(i) / 255.0
            rNew[i] = t
            gNew[i] = t * 0.88
            bNew[i] = t * 0.70
        }
        displayService.getDisplayTables[1] = (red: rNew, green: gNew, blue: bNew)

        // System event fires: must capture new baseline BEFORE re-applying Whiteout reduction
        systemEventService.triggerDisplayEvent()

        let finalTable = displayService.setDisplayTables[1]!
        XCTAssertEqual(Double(finalTable.red.last!), 0.90, accuracy: 0.005)
        XCTAssertEqual(Double(finalTable.green.last!), 0.88 * 0.90, accuracy: 0.005)
        XCTAssertEqual(Double(finalTable.blue.last!), 0.70 * 0.90, accuracy: 0.005)
    }

    func testAppRuleExitImmediatelyEvaluatesTimeRuleAndInlineEditSyncsState() {
        dm.selectedDisplayID = "all"
        dm.isEnabled = true
        dm.reduction = 0.1

        // Active midnight-crossing time rule (23:00 ~ 06:00 -> 0.5 reduction = 15%)
        clockService.mockedDate = createMockDate(hour: 23, minute: 30)
        let timeRule = TimeRule(startHour: 23, startMinute: 0, endHour: 6, endMinute: 0, reduction: 0.5, isEnabled: true)
        dm.timeRules = [timeRule]
        XCTAssertEqual(dm.activeTimeRuleId, timeRule.id)

        // Add Safari AppRule (0.8 reduction = 24%, curve 6.0)
        let safariRule = AppRule(bundleIdentifier: "com.apple.Safari", appName: "Safari", reduction: 0.8, curveExponent: 6.0, isEnabled: true)
        dm.appRules = [safariRule]

        // Switch focus to Safari -> AppRule overrides TimeRule
        workspaceService.activeAppHandler?("com.apple.Safari", "Safari")
        XCTAssertEqual(dm.activeRuleAppName, "Safari")
        XCTAssertEqual(dm.reduction, 0.8, accuracy: 0.001)
        XCTAssertEqual(dm.curveExponent, 6.0, accuracy: 0.001)

        // Inline edit of active AppRule inside appRules array must sync global UI properties immediately
        dm.appRules[0].reduction = 0.6
        dm.appRules[0].curveExponent = 2.5
        XCTAssertEqual(dm.reduction, 0.6, accuracy: 0.001)
        XCTAssertEqual(dm.curveExponent, 2.5, accuracy: 0.001)

        // Switch focus away from Safari -> TimeRule must resume IMMEDIATELY without waiting 30s timer
        workspaceService.activeAppHandler?("com.apple.finder", "Finder")
        XCTAssertNil(dm.activeRuleAppName)
        XCTAssertEqual(dm.activeTimeRuleId, timeRule.id)
        XCTAssertEqual(dm.reduction, 0.5, accuracy: 0.001)
        XCTAssertEqual(Double(displayService.setDisplayTables[1]!.red.last!), 1.0 - 0.5 * 0.3, accuracy: 0.005)
    }

    @MainActor
    func testWindowPositionStabilizerPreservesTopEdgeOnHeightChange() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 320, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.orderFront(nil)

        let stabilizer = WindowPositionStabilizer.shared
        stabilizer.releaseLock()
        stabilizer.attach(to: window)

        // Top edge (maxY) is 200 + 500 = 700
        let initialLockedOrigin = stabilizer.shouldLock(window: window, newOrigin: NSPoint(x: 90, y: 195), newHeight: 500)
        XCTAssertEqual(initialLockedOrigin.x, 100, accuracy: 0.001)
        XCTAssertEqual(initialLockedOrigin.y, 200, accuracy: 0.001)

        // Popover grows taller by +34pt (e.g. active rule banner appears): new height = 534
        // Top edge must remain pinned at 700 -> new origin.y must shift downward to 700 - 534 = 166
        let grownOrigin = stabilizer.shouldLock(window: window, newOrigin: NSPoint(x: 110, y: 210), newHeight: 534)
        XCTAssertEqual(grownOrigin.x, 100, accuracy: 0.001)
        XCTAssertEqual(grownOrigin.y, 166, accuracy: 0.001)
        XCTAssertEqual(grownOrigin.y + 534, 700, accuracy: 0.001)

        stabilizer.releaseLock()
    }
}
