import Cocoa
import CoreGraphics
import Foundation
import Combine
import ServiceManagement

/// 디스플레이 한 개의 원본 감마 테이블
private typealias GammaTable = (red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue])

/// Manages the display's gamma transfer table to reduce white point intensity.
///
/// This replicates iPad's "Reduce White Point" feature at the GPU/driver level:
///   - Black (0) stays 0 — contrast is preserved
///   - White (1.0) is scaled down to `1.0 - reduction * 0.3`  (max 30% reduction)
///   - Applies to ALL active displays (multi-monitor support)
///   - Responds to display connect/disconnect at runtime
///   - The original gamma table is saved on init and restored on quit / reset
public class DisplayManager: ObservableObject {

    // MARK: - Published State

    @Published public var reduction: Double {
        didSet {
            if !isSyncingProperties && activeRuleAppName == nil && activeTimeRuleId == nil && selectedDisplayID == "all" {
                UserDefaults.standard.set(reduction, forKey: Keys.reduction)
            }
            handleUserAdjustedReduction(reduction)
        }
    }

    @Published public var isEnabled: Bool {
        didSet {
            if !isSyncingProperties && activeRuleAppName == nil && activeTimeRuleId == nil && selectedDisplayID == "all" {
                UserDefaults.standard.set(isEnabled, forKey: Keys.isEnabled)
            }
            handleUserAdjustedEnabled(isEnabled)
        }
    }

    @Published public var curveExponent: Double {
        didSet {
            if !isSyncingProperties && activeRuleAppName == nil && activeTimeRuleId == nil && selectedDisplayID == "all" {
                UserDefaults.standard.set(curveExponent, forKey: Keys.curveExponent)
            }
            handleUserAdjustedExponent(curveExponent)
        }
    }

    @Published public var isShortcutEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isShortcutEnabled, forKey: Keys.isShortcutEnabled)
            if isShortcutEnabled, let sc = shortcut {
                shortcutService.register(sc)
            } else {
                shortcutService.unregister()
            }
        }
    }

    @Published public var shortcut: KeyShortcut? {
        didSet {
            if let sc = shortcut, let data = try? JSONEncoder().encode(sc) {
                UserDefaults.standard.set(data, forKey: Keys.shortcut)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.shortcut)
            }
            if isShortcutEnabled {
                if let sc = shortcut {
                    shortcutService.register(sc)
                } else {
                    shortcutService.unregister()
                }
            }
        }
    }

    @Published public var language: String {
        didSet { UserDefaults.standard.set(language, forKey: Keys.language) }
    }

    public var appLanguage: AppLanguage {
        get { AppLanguage(rawValue: language) ?? .en }
        set { language = newValue.rawValue }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            UserDefaults.standard.set(launchAtLogin, forKey: Keys.launchAtLogin)
            syncLaunchAtLogin()
        }
    }

    // picker selection: "all" or displayID string
    @Published public var selectedDisplayID: String = "all" {
        didSet {
            UserDefaults.standard.set(selectedDisplayID, forKey: Keys.selectedDisplayID)
            syncSelectedDisplayToGlobalProperties()
        }
    }

    @Published public var displaySettings: [String: DisplaySetting] = [:] {
        didSet {
            if let data = try? JSONEncoder().encode(displaySettings) {
                UserDefaults.standard.set(data, forKey: Keys.displaySettings)
            }
        }
    }

    /// 현재 실제 활성화된 디스플레이 설정 목록 (이름 최신화 및 동일 모델명 번호 구분 포함)
    public var activeDisplaySettings: [DisplaySetting] {
        let currentIDs = Set(originalTables.keys.map { String($0) })
        var settings = displaySettings.values
            .filter { currentIDs.contains(String($0.displayID)) }
            .sorted(by: { $0.displayID < $1.displayID })

        // 1. 최신 하드웨어 이름 실시간 반영
        for i in 0..<settings.count {
            let detected = getDisplayName(settings[i].displayID)
            if !detected.isEmpty {
                settings[i].name = detected
            }
        }

        // 2. 동일 모델 다중 모니터 구분: 동일한 이름이 2개 이상일 경우 (1), (2) 부여
        var nameCounts: [String: Int] = [:]
        for s in settings {
            nameCounts[s.name, default: 0] += 1
        }
        let duplicates = Set(nameCounts.filter { $0.value > 1 }.map { $0.key })

        if !duplicates.isEmpty {
            var nameIndices: [String: Int] = [:]
            for i in 0..<settings.count {
                if duplicates.contains(settings[i].name) {
                    nameIndices[settings[i].name, default: 0] += 1
                    let idx = nameIndices[settings[i].name]!
                    settings[i].name = "\(settings[i].name) (\(idx))"
                }
            }
        }

        return settings
    }

    @Published public var appRules: [AppRule] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(appRules) {
                UserDefaults.standard.set(data, forKey: Keys.appRules)
            }
            syncActiveAppRuleToGlobalPropertiesIfNeeded()
        }
    }

    @Published public var activeRuleAppName: String? = nil

    @Published public var timeRules: [TimeRule] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(timeRules) {
                UserDefaults.standard.set(data, forKey: Keys.timeRules)
            }
            evaluateTimeRules()
        }
    }

    @Published public var activeTimeRuleId: UUID? = nil

    // MARK: - Active Rule Pointers (Dynamic Live Access)
    public var currentActiveAppRule: AppRule? {
        guard let activeAppName = activeRuleAppName else { return nil }
        return appRules.first(where: { $0.appName == activeAppName })
    }

    public var currentActiveTimeRule: TimeRule? {
        guard let activeTimeId = activeTimeRuleId else { return nil }
        return timeRules.first(where: { $0.id == activeTimeId })
    }

    // MARK: - Services (Dependency Injection)
    private let displayService: DisplayServiceProtocol
    private let clockService: ClockServiceProtocol
    private let workspaceService: WorkspaceServiceProtocol
    private let appService: AppServiceProtocol
    private let shortcutService: ShortcutServiceProtocol
    private let systemEventService: SystemDisplayEventServiceProtocol
    private var workspaceSubscription: WorkspaceSubscription?
    private var displayEventSubscription: SystemDisplayEventSubscription?

    // MARK: - Private / App-tracking properties

    private enum Keys {
        static let reduction         = "whitePointReduction"
        static let isEnabled         = "whitePointEnabled"
        static let curveExponent     = "curveExponent"
        static let isShortcutEnabled = "isShortcutEnabled"
        static let shortcut          = "globalShortcut"
        static let language          = "language"
        static let launchAtLogin     = "launchAtLogin"
        static let selectedDisplayID = "selectedDisplayID"
        static let displaySettings   = "displaySettings"
        static let appRules          = "appRules"
        static let timeRules         = "timeRules"
    }

    private var timeRuleTimer: ClockTimer?
    private var hardwareWatchdogTimer: ClockTimer?
    private var willTerminateObserver: NSObjectProtocol?

    private let tableSize = 256
    private var gammaBufferR: [CGGammaValue] = [CGGammaValue](repeating: 0, count: 256)
    private var gammaBufferG: [CGGammaValue] = [CGGammaValue](repeating: 0, count: 256)
    private var gammaBufferB: [CGGammaValue] = [CGGammaValue](repeating: 0, count: 256)
    private var originalTables: [CGDirectDisplayID: GammaTable] = [:]
    private var isSyncingProperties = false

    // MARK: - Continuous Display Brightness Transitions
    public var isAnimationEnabled: Bool = true
    private struct DisplayTransitionState {
        var startReduction: Double
        var targetReduction: Double
        var startExponent: Double
        var targetExponent: Double
        var startTime: Date
        var duration: TimeInterval
    }
    private var transitionTimer: ClockTimer?
    private var displayTransitions: [CGDirectDisplayID: DisplayTransitionState] = [:]
    private var currentAppliedReductions: [CGDirectDisplayID: Double] = [:]
    private var currentAppliedExponents: [CGDirectDisplayID: Double] = [:]
    private var hasAppliedHardwareGamma = false

    @Published public var lastActiveAppBundleIdentifier: String?
    @Published public var lastActiveAppName: String?

    public var canAddLastActiveAppRule: Bool {
        guard let bundleID = lastActiveAppBundleIdentifier,
              let name = lastActiveAppName, !name.isEmpty else { return false }
        return !appRules.contains(where: { $0.bundleIdentifier == bundleID })
    }

    public func refreshLastActiveApp() {
        if let front = workspaceService.getFrontmostApplication() {
            self.lastActiveAppBundleIdentifier = front.bundleIdentifier
            self.lastActiveAppName = front.appName
        }
    }

    // MARK: - Init

    public init(
        displayService: DisplayServiceProtocol = LiveDisplayService(),
        clockService: ClockServiceProtocol = LiveClockService(),
        workspaceService: WorkspaceServiceProtocol = LiveWorkspaceService(),
        appService: AppServiceProtocol = LiveAppService(),
        shortcutService: ShortcutServiceProtocol = LiveShortcutService(),
        systemEventService: SystemDisplayEventServiceProtocol = LiveSystemDisplayEventService()
    ) {
        self.displayService = displayService
        self.clockService = clockService
        self.workspaceService = workspaceService
        self.appService = appService
        self.shortcutService = shortcutService
        self.systemEventService = systemEventService

        let savedReduction    = UserDefaults.standard.double(forKey: Keys.reduction)
        let savedEnabled      = UserDefaults.standard.bool(forKey: Keys.isEnabled)
        let savedExponent     = UserDefaults.standard.object(forKey: Keys.curveExponent) as? Double ?? 4.0
        let savedShortcutOn   = UserDefaults.standard.object(forKey: Keys.isShortcutEnabled) as? Bool ?? true
        let savedLanguage     = UserDefaults.standard.string(forKey: Keys.language) ?? "ko"
        let savedLaunch       = UserDefaults.standard.bool(forKey: Keys.launchAtLogin)
        let savedShortcutData = UserDefaults.standard.data(forKey: Keys.shortcut)
        let savedShortcut     = savedShortcutData.flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) }

        let savedSelectedDisplay = UserDefaults.standard.string(forKey: Keys.selectedDisplayID) ?? "all"

        var loadedDisplaySettings: [String: DisplaySetting] = [:]
        if let data = UserDefaults.standard.data(forKey: Keys.displaySettings),
           let decoded = try? JSONDecoder().decode([String: DisplaySetting].self, from: data) {
            loadedDisplaySettings = decoded
        }

        var loadedAppRules: [AppRule] = []
        if let data = UserDefaults.standard.data(forKey: Keys.appRules),
           let decoded = try? JSONDecoder().decode([AppRule].self, from: data) {
            loadedAppRules = decoded
        }

        var loadedTimeRules: [TimeRule] = []
        if let data = UserDefaults.standard.data(forKey: Keys.timeRules),
           let decoded = try? JSONDecoder().decode([TimeRule].self, from: data) {
            loadedTimeRules = decoded
        }

        self.reduction         = savedReduction
        self.isEnabled         = savedEnabled
        self.curveExponent     = savedExponent
        self.isShortcutEnabled = savedShortcutOn
        self.language          = savedLanguage
        self.launchAtLogin     = savedLaunch
        self.shortcut          = savedShortcut

        self.selectedDisplayID = savedSelectedDisplay
        self.displaySettings   = loadedDisplaySettings
        self.appRules          = loadedAppRules
        self.timeRules         = loadedTimeRules

        // Must happen after properties initialization
        saveOriginalTables()
        syncLaunchAtLogin()

        // Initialize settings for active displays
        for displayID in activeDisplayIDs() {
            let key = String(displayID)
            let detectedName = getDisplayName(displayID)
            if displaySettings[key] == nil {
                displaySettings[key] = DisplaySetting(displayID: displayID, name: detectedName, reduction: savedReduction, curveExponent: savedExponent, isEnabled: savedEnabled)
            } else if !detectedName.isEmpty && displaySettings[key]?.name != detectedName {
                displaySettings[key]?.name = detectedName
            }
        }

        if selectedDisplayID != "all" {
            syncSelectedDisplayToGlobalProperties()
        }

        // Re-apply saved setting on launch
        if hasAnyActiveDisplayReduction {
            applyReduction(animated: false)
        }

        // 글로벌 단축키 설정 (Carbon ShortcutManager)
        self.shortcutService.onTrigger = { [weak self] in
            guard let self = self, self.isShortcutEnabled else { return }
            self.setEnabled(!self.isEnabled)
        }
        if savedShortcutOn, let sc = savedShortcut {
            self.shortcutService.register(sc)
        }

        // 앱 종료 시 원본 감마 복원
        self.willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restoreOriginalTables()
        }

        // Observe system display environment changes (Night Shift, Sleep/Wake, Screen parameters, Unlock)
        self.displayEventSubscription = systemEventService.observeSystemDisplayEvents { [weak self] in
            self?.handleSystemDisplayEnvironmentChanged()
        }

        // Observe application focus change
        self.workspaceSubscription = workspaceService.observeActiveApplication { [weak self] bundleID, appName in
            self?.appDidActivate(bundleID: bundleID, appName: appName)
        }

        // Initialize last active app with currently frontmost application if available
        if let front = workspaceService.getFrontmostApplication() {
            self.lastActiveAppBundleIdentifier = front.bundleIdentifier
            self.lastActiveAppName = front.appName
        }

        // Evaluate time rules periodically
        evaluateTimeRules()
        timeRuleTimer = clockService.scheduleRepeatingTimer(interval: 30) { [weak self] in
            self?.evaluateTimeRules()
        }

        // Periodic hardware watchdog (every 2.0s) to guarantee zero loss of whitepoint reduction
        hardwareWatchdogTimer = clockService.scheduleRepeatingTimer(interval: 2.0) { [weak self] in
            self?.verifyAndSynchronizeHardwareGamma()
        }
    }

    deinit {
        transitionTimer?.invalidate()
        timeRuleTimer?.invalidate()
        hardwareWatchdogTimer?.invalidate()
        workspaceSubscription?.unsubscribe()
        displayEventSubscription?.unsubscribe()
        if let obs = willTerminateObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        restoreOriginalTables()
    }

    // MARK: - Public API

    private func effectiveTarget(for displayID: CGDirectDisplayID) -> (reduction: Double, exponent: Double, isEnabled: Bool) {
        if let appRule = currentActiveAppRule {
            return (appRule.reduction, appRule.curveExponent, appRule.isEnabled)
        } else if let timeRule = currentActiveTimeRule {
            if selectedDisplayID == "all" {
                return (timeRule.reduction, curveExponent, isEnabled)
            } else {
                let setting = displaySettings[String(displayID)]
                return (timeRule.reduction, setting?.curveExponent ?? curveExponent, setting?.isEnabled ?? isEnabled)
            }
        } else {
            let key = String(displayID)
            if let setting = displaySettings[key] {
                return (setting.reduction, setting.curveExponent, setting.isEnabled)
            }
            return (reduction, curveExponent, isEnabled)
        }
    }

    public var hasAnyActiveDisplayReduction: Bool {
        for displayID in originalTables.keys {
            let target = effectiveTarget(for: displayID)
            if target.isEnabled && target.reduction > 0.001 {
                return true
            }
        }
        return false
    }

    private func restoreColorSyncIfAllDisplaysUnreduced() {
        guard hasAppliedHardwareGamma else { return }
        let noTargetActive = !hasAnyActiveDisplayReduction
        let noAppliedActive = originalTables.keys.allSatisfy { (currentAppliedReductions[$0] ?? 0.0) <= 0.001 }
        if noTargetActive && noAppliedActive {
            hasAppliedHardwareGamma = false
            displayService.restoreColorSyncSettings()
        }
    }

    /// Apply the current `reduction` value to active displays.
    public func applyReduction(animated: Bool = true) {
        // If enabling or starting reduction from 0, refresh originalTables from hardware if unreduced
        let isStartingFromZero = currentAppliedReductions.values.allSatisfy { $0 < 0.001 }
        if isStartingFromZero {
            for displayID in activeDisplayIDs() {
                var r = [CGGammaValue](repeating: 0, count: tableSize)
                var g = [CGGammaValue](repeating: 0, count: tableSize)
                var b = [CGGammaValue](repeating: 0, count: tableSize)
                var count: UInt32 = 0
                let err = displayService.getDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b, &count)
                if (err == .success || err.rawValue == 0), count == tableSize, r[tableSize - 1] >= 0.95, !isTableDistorted(red: r, green: g, blue: b) {
                    originalTables[displayID] = (red: r, green: g, blue: b)
                }
            }
        }

        let shouldAnimate = animated && isAnimationEnabled

        if !shouldAnimate {
            transitionTimer?.invalidate()
            transitionTimer = nil
            displayTransitions.removeAll()
        }

        for displayID in originalTables.keys.sorted() {
            let target = effectiveTarget(for: displayID)
            let finalTargetReduction = target.isEnabled ? target.reduction : 0.0
            let finalTargetExponent = target.exponent

            if !shouldAnimate {
                currentAppliedReductions[displayID] = finalTargetReduction
                currentAppliedExponents[displayID] = finalTargetExponent
                applyHardwareGamma(displayID: displayID, reduction: finalTargetReduction, exponent: finalTargetExponent)
                continue
            }

            // Animated mode
            let currentRed = currentAppliedReductions[displayID] ?? 0.0
            let currentExp = currentAppliedExponents[displayID] ?? curveExponent

            let redDiff = abs(finalTargetReduction - currentRed)
            let expDiff = abs(finalTargetExponent - currentExp)

            if redDiff < 0.001 && expDiff < 0.01 {
                displayTransitions.removeValue(forKey: displayID)
                currentAppliedReductions[displayID] = finalTargetReduction
                currentAppliedExponents[displayID] = finalTargetExponent
                applyHardwareGamma(displayID: displayID, reduction: finalTargetReduction, exponent: finalTargetExponent)
                continue
            }

            // Calibrated duration: ~0.30-0.35s for On/Off toggle & large jumps, ~0.16-0.20s for small slider adjustments
            let duration: TimeInterval = min(0.35, max(0.16, redDiff * 0.9))
            displayTransitions[displayID] = DisplayTransitionState(
                startReduction: currentRed,
                targetReduction: finalTargetReduction,
                startExponent: currentExp,
                targetExponent: finalTargetExponent,
                startTime: clockService.currentDate(),
                duration: duration
            )
        }

        if shouldAnimate {
            if displayTransitions.isEmpty {
                transitionTimer?.invalidate()
                transitionTimer = nil
                restoreColorSyncIfAllDisplaysUnreduced()
            } else if transitionTimer == nil {
                transitionTimer = clockService.scheduleRepeatingTimer(interval: 1.0 / 60.0) { [weak self] in
                    self?.transitionTick()
                }
            }
        } else {
            restoreColorSyncIfAllDisplaysUnreduced()
        }
    }

    private func transitionTick() {
        guard !displayTransitions.isEmpty else {
            transitionTimer?.invalidate()
            transitionTimer = nil
            return
        }

        let now = clockService.currentDate()
        var completedDisplays: [CGDirectDisplayID] = []

        for (displayID, state) in displayTransitions {
            let elapsed = now.timeIntervalSince(state.startTime)
            let progress = min(1.0, max(0.0, elapsed / state.duration))

            // Smooth natural ease-out: f(p) = 1.0 - (1.0 - p)^2.2
            let eased = 1.0 - pow(1.0 - progress, 2.2)

            let interpRed = state.startReduction + (state.targetReduction - state.startReduction) * eased
            let interpExp = state.startExponent + (state.targetExponent - state.startExponent) * eased

            currentAppliedReductions[displayID] = interpRed
            currentAppliedExponents[displayID] = interpExp
            applyHardwareGamma(displayID: displayID, reduction: interpRed, exponent: interpExp)

            if progress >= 1.0 {
                completedDisplays.append(displayID)
            }
        }

        for displayID in completedDisplays {
            if let state = displayTransitions[displayID] {
                currentAppliedReductions[displayID] = state.targetReduction
                currentAppliedExponents[displayID] = state.targetExponent
                applyHardwareGamma(displayID: displayID, reduction: state.targetReduction, exponent: state.targetExponent)
            }
            displayTransitions.removeValue(forKey: displayID)
        }

        if displayTransitions.isEmpty {
            transitionTimer?.invalidate()
            transitionTimer = nil
            restoreColorSyncIfAllDisplaysUnreduced()
        }
    }

    private func applyHardwareGamma(displayID: CGDirectDisplayID, reduction: Double, exponent: Double) {
        guard let tables = originalTables[displayID] else { return }

        guard reduction > 0.001 else {
            var r = tables.red
            var g = tables.green
            var b = tables.blue
            _ = displayService.setDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b)
            return
        }

        hasAppliedHardwareGamma = true
        let maxOutput = CGGammaValue(1.0 - reduction * 0.3)
        let exp = CGGammaValue(exponent)

        for i in 0..<tableSize {
            let t = CGGammaValue(i) / CGGammaValue(tableSize - 1)
            let sf = 1.0 - pow(t, exp) * (1.0 - maxOutput)
            gammaBufferR[i] = tables.red[i]   * sf
            gammaBufferG[i] = tables.green[i] * sf
            gammaBufferB[i] = tables.blue[i]  * sf
        }
        _ = displayService.setDisplayTransferByTable(displayID, UInt32(tableSize), &gammaBufferR, &gammaBufferG, &gammaBufferB)
    }

    /// Toggle the effect on/off.
    public func setEnabled(_ enabled: Bool) {
        if isEnabled != enabled {
            isEnabled = enabled
        } else {
            applyReduction()
        }
    }

    /// Restore original tables and quit.
    public func quit() {
        restoreOriginalTables()
        UserDefaults.standard.synchronize()
        if NSApp != nil {
            NSApplication.shared.terminate(nil)
        } else {
            exit(0)
        }
    }

    // MARK: - Monitor/App Rule Management

    public func getDisplayName(_ displayID: CGDirectDisplayID) -> String {
        if let name = displayService.getDisplayName(displayID), !name.isEmpty {
            return name
        }
        return "\(LocalizedStrings.externalDisplay(lang: appLanguage)) (\(displayID))"
    }

    public func addAppRuleForLastActiveApp() {
        if lastActiveAppBundleIdentifier == nil || lastActiveAppName == nil {
            if let front = workspaceService.getFrontmostApplication() {
                self.lastActiveAppBundleIdentifier = front.bundleIdentifier
                self.lastActiveAppName = front.appName
            }
        }

        guard let bundleID = lastActiveAppBundleIdentifier,
              let name = lastActiveAppName else { return }

        if appRules.contains(where: { $0.bundleIdentifier == bundleID }) {
            return
        }

        let rule = AppRule(bundleIdentifier: bundleID, appName: name, reduction: reduction, curveExponent: curveExponent, isEnabled: isEnabled)
        appRules.append(rule)

        activeRuleAppName = name
        applyReduction()
    }

    public func deleteAppRule(at index: Int) {
        guard index >= 0 && index < appRules.count else { return }
        let rule = appRules[index]
        appRules.remove(at: index)

        if activeRuleAppName == rule.appName {
            activeRuleAppName = nil
            activeTimeRuleId = nil
            syncSelectedDisplayToGlobalProperties()
            evaluateTimeRules(shouldApply: false)
            applyReduction()
        }
    }

    public func getAppIcon(bundleIdentifier: String) -> NSImage? {
        return workspaceService.getAppIcon(bundleIdentifier: bundleIdentifier)
    }

    public func addTimeRule() {
        let calendar = Calendar.current
        let now = clockService.currentDate()
        let hour = calendar.component(.hour, from: now)
        let endHour = (hour + 1) % 24
        
        let newRule = TimeRule(startHour: hour, startMinute: 0, endHour: endHour, endMinute: 0, reduction: 0.5, isEnabled: true)
        timeRules.append(newRule)
    }

    public func deleteTimeRule(at index: Int) {
        guard index >= 0 && index < timeRules.count else { return }
        let rule = timeRules[index]
        timeRules.remove(at: index)

        if activeTimeRuleId == rule.id {
            activeTimeRuleId = nil
            syncSelectedDisplayToGlobalProperties()
            applyReduction()
        }
    }

    public func evaluateTimeRules(shouldApply: Bool = true) {
        let anyDisplayEnabled: Bool = (selectedDisplayID == "all")
            ? isEnabled
            : (isEnabled || originalTables.keys.contains { displaySettings[String($0)]?.isEnabled == true })

        guard anyDisplayEnabled else {
            if activeTimeRuleId != nil {
                activeTimeRuleId = nil
            }
            return
        }

        // App rule has precedence. If app rule is active, we don't apply time rules.
        if activeRuleAppName != nil {
            return
        }

        let calendar = Calendar.current
        let now = clockService.currentDate()
        let currentHour = calendar.component(.hour, from: now)
        let currentMinute = calendar.component(.minute, from: now)
        let currentMinutes = currentHour * 60 + currentMinute

        var matchedRule: TimeRule? = nil
        for rule in timeRules {
            guard rule.isEnabled else { continue }
            let start = rule.startHour * 60 + rule.startMinute
            let end = rule.endHour * 60 + rule.endMinute

            let isActive: Bool
            if start <= end {
                isActive = (currentMinutes >= start && currentMinutes < end)
            } else {
                // Crosses midnight
                isActive = (currentMinutes >= start || currentMinutes < end)
            }

            if isActive {
                matchedRule = rule
                break
            }
        }

        if let rule = matchedRule {
            if activeTimeRuleId != rule.id {
                activeTimeRuleId = rule.id
                
                isSyncingProperties = true
                self.reduction = rule.reduction
                isSyncingProperties = false
                
                if shouldApply {
                    applyReduction()
                }
            } else {
                // Same rule remains active, but check if reduction property changed
                if abs(self.reduction - rule.reduction) > 0.001 {
                    isSyncingProperties = true
                    self.reduction = rule.reduction
                    isSyncingProperties = false
                    if shouldApply {
                        applyReduction()
                    }
                }
            }
        } else {
            if activeTimeRuleId != nil {
                activeTimeRuleId = nil
                syncSelectedDisplayToGlobalProperties()
                if shouldApply {
                    applyReduction()
                }
            }
        }
    }

    private func syncActiveAppRuleToGlobalPropertiesIfNeeded() {
        guard !isSyncingProperties, let rule = currentActiveAppRule else { return }
        if abs(self.reduction - rule.reduction) > 0.001 ||
           abs(self.curveExponent - rule.curveExponent) > 0.001 ||
           self.isEnabled != rule.isEnabled {
            isSyncingProperties = true
            self.reduction = rule.reduction
            self.curveExponent = rule.curveExponent
            self.isEnabled = rule.isEnabled
            isSyncingProperties = false
        }
    }

    // MARK: - Private Helpers

    private func handleUserAdjustedReduction(_ val: Double) {
        guard !isSyncingProperties else { return }

        if let activeAppName = activeRuleAppName,
           let index = appRules.firstIndex(where: { $0.appName == activeAppName }) {
            appRules[index].reduction = val
            applyReduction()
            return
        }

        if let activeTimeId = activeTimeRuleId,
           let index = timeRules.firstIndex(where: { $0.id == activeTimeId }) {
            timeRules[index].reduction = val
            applyReduction()
            return
        }

        if selectedDisplayID == "all" {
            var updated = displaySettings
            for key in updated.keys {
                updated[key]?.reduction = val
            }
            displaySettings = updated
        } else {
            displaySettings[selectedDisplayID]?.reduction = val
        }
        applyReduction()
    }

    private func handleUserAdjustedExponent(_ val: Double) {
        guard !isSyncingProperties else { return }

        if let activeAppName = activeRuleAppName,
           let index = appRules.firstIndex(where: { $0.appName == activeAppName }) {
            appRules[index].curveExponent = val
            applyReduction()
            return
        }

        if selectedDisplayID == "all" {
            var updated = displaySettings
            for key in updated.keys {
                updated[key]?.curveExponent = val
            }
            displaySettings = updated
        } else {
            displaySettings[selectedDisplayID]?.curveExponent = val
        }
        applyReduction()
    }

    private func handleUserAdjustedEnabled(_ val: Bool) {
        guard !isSyncingProperties else { return }

        if let activeAppName = activeRuleAppName,
           let index = appRules.firstIndex(where: { $0.appName == activeAppName }) {
            appRules[index].isEnabled = val
            applyReduction()
            return
        }

        if selectedDisplayID == "all" {
            var updated = displaySettings
            for key in updated.keys {
                updated[key]?.isEnabled = val
            }
            displaySettings = updated
        } else {
            displaySettings[selectedDisplayID]?.isEnabled = val
        }
        applyReduction()
    }

    private func syncSelectedDisplayToGlobalProperties() {
        isSyncingProperties = true
        defer { isSyncingProperties = false }

        if selectedDisplayID == "all" {
            let savedReduction = UserDefaults.standard.double(forKey: Keys.reduction)
            let savedEnabled   = UserDefaults.standard.bool(forKey: Keys.isEnabled)
            let savedExponent  = UserDefaults.standard.object(forKey: Keys.curveExponent) as? Double ?? 4.0

            self.reduction = savedReduction
            self.isEnabled = savedEnabled
            self.curveExponent = savedExponent
        } else if let setting = displaySettings[selectedDisplayID] {
            self.reduction = setting.reduction
            self.isEnabled = setting.isEnabled
            self.curveExponent = setting.curveExponent
        } else {
            self.selectedDisplayID = "all"
            let savedReduction = UserDefaults.standard.double(forKey: Keys.reduction)
            let savedEnabled   = UserDefaults.standard.bool(forKey: Keys.isEnabled)
            let savedExponent  = UserDefaults.standard.object(forKey: Keys.curveExponent) as? Double ?? 4.0

            self.reduction = savedReduction
            self.isEnabled = savedEnabled
            self.curveExponent = savedExponent
        }
    }

    private func appDidActivate(bundleID: String, appName: String) {
        lastActiveAppBundleIdentifier = bundleID
        lastActiveAppName = appName

        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }) {
            activeRuleAppName = rule.appName

            isSyncingProperties = true
            self.reduction = rule.reduction
            self.curveExponent = rule.curveExponent
            self.isEnabled = rule.isEnabled
            isSyncingProperties = false

            applyReduction()
        } else {
            if activeRuleAppName != nil {
                activeRuleAppName = nil
                activeTimeRuleId = nil
                syncSelectedDisplayToGlobalProperties()
                evaluateTimeRules(shouldApply: false)
                applyReduction()
            }
        }
    }

    /// 현재 연결된 모든 활성 디스플레이 ID 반환
    private func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        _ = displayService.getActiveDisplayList(0, nil, &count)
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        _ = displayService.getActiveDisplayList(count, &ids, &count)
        return ids
    }

    /// 모든 활성 디스플레이의 원본 감마 테이블 저장 (왜곡 방지 가드 포함)
    private func saveOriginalTables() {
        for displayID in activeDisplayIDs() {
            var r = [CGGammaValue](repeating: 0, count: tableSize)
            var g = [CGGammaValue](repeating: 0, count: tableSize)
            var b = [CGGammaValue](repeating: 0, count: tableSize)
            var count: UInt32 = 0
            _ = displayService.getDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b, &count)

            if isTableDistorted(red: r, green: g, blue: b) {
                print("⚠️ Warning: Display \(displayID) gamma is already distorted. Initializing with Linear Table.")
                originalTables[displayID] = generateLinearTable()
            } else {
                originalTables[displayID] = (red: r, green: g, blue: b)
            }
        }
    }

    /// 모든 디스플레이를 원본 감마로 복원
    private func restoreOriginalTables() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        displayTransitions.removeAll()
        currentAppliedReductions.removeAll()
        currentAppliedExponents.removeAll()
        hasAppliedHardwareGamma = false
        guard !originalTables.isEmpty else {
            displayService.restoreColorSyncSettings()
            return
        }
        for displayID in originalTables.keys.sorted() {
            guard let tables = originalTables[displayID] else { continue }
            var r = tables.red
            var g = tables.green
            var b = tables.blue
            _ = displayService.setDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b)
        }
        displayService.restoreColorSyncSettings()
    }

    /// 모니터 연결/해제 시 호출 — 새 디스플레이 추가, 제거된 디스플레이 정리
    private func refreshDisplayConfiguration(applyImmediately: Bool = true) {
        let currentIDs = Set(activeDisplayIDs())
        let knownIDs   = Set(originalTables.keys)

        let baselineReduction: Double
        let baselineExponent: Double
        let baselineEnabled: Bool
        if selectedDisplayID == "all" {
            baselineReduction = reduction
            baselineExponent = curveExponent
            baselineEnabled = isEnabled
        } else {
            baselineReduction = UserDefaults.standard.double(forKey: Keys.reduction)
            baselineExponent = UserDefaults.standard.object(forKey: Keys.curveExponent) as? Double ?? 4.0
            baselineEnabled = UserDefaults.standard.bool(forKey: Keys.isEnabled)
        }

        // 새로 연결된 모니터: 원본 테이블 저장 후 즉시 감소 적용
        for id in currentIDs.subtracting(knownIDs) {
            var r = [CGGammaValue](repeating: 0, count: tableSize)
            var g = [CGGammaValue](repeating: 0, count: tableSize)
            var b = [CGGammaValue](repeating: 0, count: tableSize)
            var count: UInt32 = 0
            _ = displayService.getDisplayTransferByTable(id, UInt32(tableSize), &r, &g, &b, &count)

            if isTableDistorted(red: r, green: g, blue: b) {
                print("⚠️ Warning: Newly connected Display \(id) gamma is distorted. Initializing with Linear Table.")
                originalTables[id] = generateLinearTable()
            } else {
                originalTables[id] = (red: r, green: g, blue: b)
            }

            let key = String(id)
            let detectedName = getDisplayName(id)
            if displaySettings[key] == nil {
                displaySettings[key] = DisplaySetting(displayID: id, name: detectedName, reduction: baselineReduction, curveExponent: baselineExponent, isEnabled: baselineEnabled)
            } else if !detectedName.isEmpty {
                displaySettings[key]?.name = detectedName
            }
        }

        // 연결 해제된 모니터: 테이블 제거
        for id in knownIDs.subtracting(currentIDs) {
            originalTables.removeValue(forKey: id)
            displayTransitions.removeValue(forKey: id)
            currentAppliedReductions.removeValue(forKey: id)
            currentAppliedExponents.removeValue(forKey: id)
        }

        if selectedDisplayID != "all" && !currentIDs.contains(where: { String($0) == selectedDisplayID }) {
            selectedDisplayID = "all"
        }

        if applyImmediately {
            applyReduction(animated: false)
        }
    }

    /// 로그인 시 자동 실행 등록/해제 동기화
    private func syncLaunchAtLogin() {
        if launchAtLogin {
            if !appService.isRegisteredForLaunchAtLogin {
                do {
                    try appService.registerForLaunchAtLogin()
                } catch {
                    print("Failed to register SMAppService: \(error)")
                }
            }
        } else {
            if appService.isRegisteredForLaunchAtLogin {
                do {
                    try appService.unregisterForLaunchAtLogin()
                } catch {
                    print("Failed to unregister SMAppService: \(error)")
                }
            }
        }
    }

    // MARK: - Hardware Synchronization & Night Shift Recovery

    public func handleSystemDisplayEnvironmentChanged() {
        refreshDisplayConfiguration(applyImmediately: false)
        for displayID in activeDisplayIDs() {
            var r = [CGGammaValue](repeating: 0, count: tableSize)
            var g = [CGGammaValue](repeating: 0, count: tableSize)
            var b = [CGGammaValue](repeating: 0, count: tableSize)
            var count: UInt32 = 0
            let err = displayService.getDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b, &count)
            if (err == .success || err.rawValue == 0), count == tableSize, r[tableSize - 1] >= 0.95, !isTableDistorted(red: r, green: g, blue: b) {
                originalTables[displayID] = (red: r, green: g, blue: b)
            }
        }
        if hasAnyActiveDisplayReduction {
            applyReduction(animated: false)
        }
    }

    public func verifyAndSynchronizeHardwareGamma() {
        guard hasAnyActiveDisplayReduction else { return }
        guard displayTransitions.isEmpty else { return }
        synchronizeHardwareGamma(forceReapply: false)
    }

    private func synchronizeHardwareGamma(forceReapply: Bool) {
        let activeIDs = activeDisplayIDs()
        for displayID in activeIDs {
            var r = [CGGammaValue](repeating: 0, count: tableSize)
            var g = [CGGammaValue](repeating: 0, count: tableSize)
            var b = [CGGammaValue](repeating: 0, count: tableSize)
            var count: UInt32 = 0
            let err = displayService.getDisplayTransferByTable(displayID, UInt32(tableSize), &r, &g, &b, &count)
            guard err == .success || err.rawValue == 0, count == tableSize else { continue }
            
            let rLast = r[tableSize - 1]
            let target = effectiveTarget(for: displayID)
            let targetReduction = target.reduction
            let targetExponent = target.exponent
            let targetEnabled = target.isEnabled
            
            guard targetEnabled && targetReduction > 0.001 else { continue }
            let expectedMaxOutput = CGGammaValue(1.0 - targetReduction * 0.3)
            
            // If the hardware table's top point is close to 1.0 (e.g. >= 0.98, or notably higher than expectedMaxOutput),
            // it means macOS / Night Shift / True Tone reset or replaced the hardware gamma table!
            let isResetBySystem = (rLast > expectedMaxOutput + 0.035) || (rLast >= 0.985)
            
            if forceReapply || isResetBySystem {
                // If rLast >= 0.95, this new table is a fresh, unreduced baseline from the system
                // (e.g. containing updated Night Shift / True Tone color temperature!).
                if rLast >= 0.95 && !isTableDistorted(red: r, green: g, blue: b) {
                    originalTables[displayID] = (red: r, green: g, blue: b)
                }
                
                currentAppliedReductions[displayID] = targetReduction
                currentAppliedExponents[displayID] = targetExponent
                applyHardwareGamma(displayID: displayID, reduction: targetReduction, exponent: targetExponent)
            }
        }
    }

    // MARK: - Private Refactoring Helpers

    private func isTableDistorted(red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]) -> Bool {
        guard red.count == tableSize, green.count == tableSize, blue.count == tableSize else { return true }
        let rLast = red[tableSize - 1]
        let gLast = green[tableSize - 1]
        
        // If the red channel is at full output (>= 0.95), this is not Whiteout reduction.
        // It could be Night Shift or a warm color profile where blue/green are naturally lower.
        if rLast >= 0.95 {
            return false
        }
        
        // If red & green channels are uniformly depressed below 0.92,
        // it indicates an un-restored Whiteout reduction from a previous crash/kill.
        return rLast < 0.92 && gLast < 0.92
    }

    private func generateLinearTable() -> GammaTable {
        var r = [CGGammaValue](repeating: 0, count: tableSize)
        var g = [CGGammaValue](repeating: 0, count: tableSize)
        var b = [CGGammaValue](repeating: 0, count: tableSize)
        for i in 0..<tableSize {
            let val = CGGammaValue(i) / CGGammaValue(tableSize - 1)
            r[i] = val
            g[i] = val
            b[i] = val
        }
        return (red: r, green: g, blue: b)
    }
}
