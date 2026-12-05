import AppKit
import AVFoundation
import ApplicationServices

/// Live status of the three permissions. Views poll `refresh()` while they are on screen.
@Observable @MainActor
final class Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case screen, microphone, accessibility
        var id: String { rawValue }

        var title: String {
            switch self {
            case .screen: "Screen Recording"
            case .microphone: "Microphone"
            case .accessibility: "Accessibility"
            }
        }

        var reason: String {
            switch self {
            case .screen: "To capture what you show on screen"
            case .microphone: "To record your explanation"
            case .accessibility: "To record clicks and cursor position — never keystrokes"
            }
        }

        var settingsURL: URL {
            let pane = switch self {
            case .screen: "Privacy_ScreenCapture"
            case .microphone: "Privacy_Microphone"
            case .accessibility: "Privacy_Accessibility"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        }
    }

    private(set) var granted: [Kind: Bool] = [:]

    init() { refresh() }

    var allGranted: Bool { Kind.allCases.allSatisfy { granted[$0] == true } }
    var grantedCount: Int { Kind.allCases.filter { granted[$0] == true }.count }

    func refresh() {
        let new: [Kind: Bool] = [
            .screen: CGPreflightScreenCaptureAccess(),
            .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            .accessibility: AXIsProcessTrusted(),
        ]
        if new != granted { granted = new }
    }

    /// The first time, show the system prompt (it also adds the app to the list in System Settings).
    /// After that macOS won't prompt again, so open the right System Settings pane instead.
    func request(_ kind: Kind) {
        let askedKey = "askedPermission.\(kind.rawValue)"
        switch kind {
        case .microphone where AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case .screen where !UserDefaults.standard.bool(forKey: askedKey):
            UserDefaults.standard.set(true, forKey: askedKey)
            CGRequestScreenCaptureAccess()
        case .accessibility where !UserDefaults.standard.bool(forKey: askedKey):
            UserDefaults.standard.set(true, forKey: askedKey)
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        default:
            NSWorkspace.shared.open(kind.settingsURL)
        }
    }
}
