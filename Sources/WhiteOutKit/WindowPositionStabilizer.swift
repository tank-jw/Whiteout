import AppKit
import SwiftUI

/// WindowPositionStabilizer freezes the popover window's complete 2D position (X and Y coordinates)
/// while it is visible on screen. This prevents the window from jittering or shifting horizontally
/// or vertically when menu bar item contents change (e.g. when toggling On/Off and ratio numbers appear/disappear).
@MainActor
public final class WindowPositionStabilizer: NSObject {
    public static let shared = WindowPositionStabilizer()

    private var isSwizzled = false
    private weak var targetWindow: NSWindow?
    private var lockedOriginX: CGFloat?
    private var lockedMaxY: CGFloat?

    public func start() {
        guard !isSwizzled else { return }
        isSwizzled = true

        let windowClass: AnyClass = NSWindow.self

        if let origOrigin = class_getInstanceMethod(windowClass, #selector(NSWindow.setFrameOrigin(_:))),
           let swizOrigin = class_getInstanceMethod(windowClass, #selector(NSWindow.whiteout_setFrameOrigin(_:))) {
            method_exchangeImplementations(origOrigin, swizOrigin)
        }

        if let origFrame = class_getInstanceMethod(windowClass, #selector(NSWindow.setFrame(_:display:))),
           let swizFrame = class_getInstanceMethod(windowClass, #selector(NSWindow.whiteout_setFrame(_:display:))) {
            method_exchangeImplementations(origFrame, swizFrame)
        }

        if let origFrameAnim = class_getInstanceMethod(windowClass, #selector(NSWindow.setFrame(_:display:animate:))),
           let swizFrameAnim = class_getInstanceMethod(windowClass, #selector(NSWindow.whiteout_setFrame(_:display:animate:))) {
            method_exchangeImplementations(origFrameAnim, swizFrameAnim)
        }
    }

    private func isValidOnScreenFrame(_ frame: NSRect) -> Bool {
        if !NSScreen.screens.isEmpty {
            return NSScreen.screens.contains { $0.frame.insetBy(dx: -60, dy: -60).intersects(frame) }
        }
        return frame.origin.x > -2000 && frame.origin.y > -2000
    }

    public func attach(to window: NSWindow, yOffset: CGFloat = 0) {
        start()

        // If already locked for this exact window, avoid re-applying offset or overwriting origin
        if targetWindow === window, lockedOriginX != nil, lockedMaxY != nil {
            return
        }

        self.targetWindow = window
        if isValidOnScreenFrame(window.frame) {
            var targetOrigin = window.frame.origin
            targetOrigin.y += yOffset
            self.lockedOriginX = targetOrigin.x
            self.lockedMaxY = targetOrigin.y + window.frame.height
            if yOffset != 0 {
                window.setFrameOrigin(targetOrigin)
            }
        }

        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowClosed),
            name: NSWindow.didResignKeyNotification,
            object: window
        )

        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowClosed),
            name: NSWindow.willCloseNotification,
            object: window
        )

        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowClosed),
            name: NSWindow.didChangeScreenNotification,
            object: window
        )
    }

    @objc private func handleWindowClosed() {
        lockedOriginX = nil
        lockedMaxY = nil
        targetWindow = nil
    }

    public func releaseLock() {
        lockedOriginX = nil
        lockedMaxY = nil
        targetWindow = nil
    }

    public func shouldLock(window: NSWindow, newOrigin: NSPoint, newHeight: CGFloat? = nil) -> NSPoint {
        guard window === targetWindow,
              let lockedX = lockedOriginX,
              let lockedTopY = lockedMaxY else {
            return newOrigin
        }

        let effectiveHeight = newHeight ?? window.frame.height
        return NSPoint(x: lockedX, y: lockedTopY - effectiveHeight)
    }
}

extension NSWindow {
    @objc func whiteout_setFrameOrigin(_ pt: NSPoint) {
        let finalOrigin = WindowPositionStabilizer.shared.shouldLock(window: self, newOrigin: pt)
        self.whiteout_setFrameOrigin(finalOrigin)
    }

    @objc func whiteout_setFrame(_ rect: NSRect, display: Bool) {
        var finalRect = rect
        let finalOrigin = WindowPositionStabilizer.shared.shouldLock(window: self, newOrigin: rect.origin, newHeight: rect.size.height)
        finalRect.origin = finalOrigin
        self.whiteout_setFrame(finalRect, display: display)
    }

    @objc func whiteout_setFrame(_ rect: NSRect, display: Bool, animate: Bool) {
        var finalRect = rect
        let finalOrigin = WindowPositionStabilizer.shared.shouldLock(window: self, newOrigin: rect.origin, newHeight: rect.size.height)
        finalRect.origin = finalOrigin
        self.whiteout_setFrame(finalRect, display: display, animate: animate)
    }
}
