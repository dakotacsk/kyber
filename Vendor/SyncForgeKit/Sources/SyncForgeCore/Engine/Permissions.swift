import AVFoundation
import Foundation

/// System Audio Recording permission (TCC service `kTCCServiceAudioCapture`).
public enum SystemAudioPermission {
    public enum Status: Sendable, Equatable { case authorized, denied, unknown }

    // kyber.: the private TCC preflight lookup was removed. There is no public API to query this
    // permission, so the status is always unknown; the app detects a blocked tap from its output.
    public static func status() -> Status { .unknown }

    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}

/// Microphone permission (public AVFoundation API).
public enum MicrophonePermission {
    public enum Status: Sendable, Equatable { case authorized, denied, notDetermined }

    public static func status() -> Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    public static func request() async -> Bool {
        if status() == .authorized { return true }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}
