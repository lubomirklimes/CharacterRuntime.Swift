// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.

import Foundation
#if os(iOS)
import AVFoundation
#endif

/// How a `CharacterHost` treats the application's audio session (iOS; ignored on macOS, which has no audio session).
public enum AudioSessionPolicy: Sendable {
    /// When the application left the shared session at the system default category, the host sets `.playback` with `.mixWithOthers`
    /// (character speech plays with the ring/silent switch on and does not stop other apps' audio) and activates it. A category the
    /// application chose is never changed.
    case automatic
    /// The application configures and activates the session itself.
    case managedByApplication
}

/// The iOS audio-session integration of `CharacterHost` (no-ops elsewhere).
enum AudioSessionSupport {
    enum Interruption { case began, ended }

    /// Applies `policy` (see `AudioSessionPolicy.automatic`). Returns whether the host changed the session.
    @discardableResult
    static func configure(_ policy: AudioSessionPolicy) -> Bool {
        #if os(iOS)
        guard case .automatic = policy else { return false }
        let session = AVAudioSession.sharedInstance()
        guard session.category == .soloAmbient else { return false } // the application chose a category: keep it
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            return true
        } catch { return false }
        #else
        return false
        #endif
    }

    #if os(iOS)
    static let interruptionNotification = AVAudioSession.interruptionNotification
    static let routeChangeNotification = AVAudioSession.routeChangeNotification

    static func interruption(_ note: Notification) -> Interruption? {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began: return .began
        case .ended: return .ended
        @unknown default: return nil
        }
    }
    static func deviceLost(_ note: Notification) -> Bool {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return false }
        return AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
    }
    #endif
}
