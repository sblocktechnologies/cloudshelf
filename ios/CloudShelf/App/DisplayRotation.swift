import SwiftUI

/// The screen rotation setting, one for the whole app (`DisplayRotationPreference.kt`). iOS cannot
/// turn against the system's rotation lock, so Android's "Always rotate" is not offered: a stored
/// `always_rotate`, like any unknown value, reads as Follow System.
nonisolated enum DisplayRotation: String, CaseIterable, Sendable {
    case followSystem = "follow_android"
    case lockCurrent = "lock_current"

    static let key = "display_rotation"

    var label: String {
        switch self {
        case .followSystem: "Follow System"
        case .lockCurrent: "Lock current"
        }
    }

    var next: DisplayRotation { self == .followSystem ? .lockCurrent : .followSystem }

    static func from(stored: String?) -> DisplayRotation { stored.flatMap(DisplayRotation.init(rawValue:)) ?? .followSystem }

    static func read(_ defaults: UserDefaults = .standard) -> DisplayRotation { from(stored: defaults.string(forKey: key)) }
}

/// Applies the setting. Locking freezes the orientation the screen has at that moment, as Android's
/// `SCREEN_ORIENTATION_LOCKED` does, and one mask covers every screen of the app.
///
/// An iPhone obeys the mask. An iPad ignores it, because its windows can be resized, and asks each
/// view controller whether it prefers the orientation locked. Both are answered from here.
enum DisplayRotationController {
    /// The orientations the app allows now. The app delegate returns it to UIKit.
    private(set) static var mask: UIInterfaceOrientationMask = .all
    /// True while the setting is "Lock current". Every view controller of the app reports it.
    private(set) static var locked = false

    /// Call once the window is on screen, and after every change of the setting.
    static func apply(_ setting: DisplayRotation = .read()) {
        UIViewController.answerOrientationLockFromTheSetting()
        locked = setting == .lockCurrent
        switch setting {
        case .followSystem: mask = .all
        case .lockCurrent: mask = currentMask() ?? mask
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                // A cover over the screen is a controller of its own, and it is asked too.
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    current.setNeedsUpdateOfPrefersInterfaceOrientationLocked()
                    controller = current.presentedViewController
                }
            }
            if setting == .lockCurrent { scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in } }
        }
    }

    static func writeAndApply(_ setting: DisplayRotation) {
        UserDefaults.standard.set(setting.rawValue, forKey: DisplayRotation.key)
        apply(setting)
    }

    static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask? {
        switch orientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }

    private static func currentMask() -> UIInterfaceOrientationMask? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene.flatMap { mask(for: $0.effectiveGeometry.interfaceOrientation) }
    }
}

extension UIViewController {
    private static var answersOrientationLock = false

    @objc private var settingPrefersInterfaceOrientationLocked: Bool { DisplayRotationController.locked }

    /// SwiftUI makes the app's view controllers and has no modifier for this preference, so the
    /// answer of every view controller is replaced once with the setting's.
    fileprivate static func answerOrientationLockFromTheSetting() {
        guard !answersOrientationLock else { return }
        answersOrientationLock = true
        guard let system = class_getInstanceMethod(UIViewController.self, #selector(getter: prefersInterfaceOrientationLocked)),
              let ours = class_getInstanceMethod(UIViewController.self, #selector(getter: settingPrefersInterfaceOrientationLocked))
        else { return }
        method_exchangeImplementations(system, ours)
    }
}

/// Answers UIKit's question about orientations. SwiftUI's app has no other place for it.
final class ShellAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        DisplayRotationController.mask
    }
}
