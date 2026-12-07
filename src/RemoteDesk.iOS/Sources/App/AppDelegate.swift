import UIKit
import AVFoundation
import Combine

/// Global iOS orientation lock & low-latency AVAudioSession coordinator.
@MainActor
public final class OrientationManager: ObservableObject {
    public static let shared = OrientationManager()

    @Published public private(set) var isSessionActive: Bool = false
    @Published public private(set) var isPortraitSessionMode: Bool = false

    private init() {}

    public func enterRemoteSession(preferPortrait: Bool = false) {
        isSessionActive = true
        isPortraitSessionMode = preferPortrait
        applyCurrentOrientationLock()
    }

    public func toggleSessionPortraitMode() {
        guard isSessionActive else { return }
        isPortraitSessionMode.toggle()
        applyCurrentOrientationLock()
    }

    public func setSessionPortraitMode(_ portrait: Bool) {
        guard isSessionActive else { return }
        isPortraitSessionMode = portrait
        applyCurrentOrientationLock()
    }

    public func exitRemoteSession() {
        isSessionActive = false
        isPortraitSessionMode = false
        applyCurrentOrientationLock()
    }

    public func applyCurrentOrientationLock() {
        let mask: UIInterfaceOrientationMask
        if isSessionActive {
            mask = isPortraitSessionMode ? .portrait : .landscape
        } else {
            mask = UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        }
        AppDelegate.orientationLock = mask
        requestGeometryUpdate(mask: mask)
    }

    private func requestGeometryUpdate(mask: UIInterfaceOrientationMask) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
            windowScene.requestGeometryUpdate(prefs) { _ in }
        }
    }
}

/// Configures low-latency `.playback` AVAudioSession (~5 ms buffer) for remote audio.
/// Runs on a dedicated serial background queue so `mediaserverd` XPC never blocks the main thread.
public enum IOSAudioSessionConfigurator {
    private static let audioQueue = DispatchQueue(
        label: "com.remotedesk.ios.audio-session",
        qos: .userInitiated
    )

    public static func configureLowLatencyPlayback() {
        audioQueue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default, options: [])
                try session.setPreferredSampleRate(48_000)
                try session.setPreferredIOBufferDuration(0.005)
                try session.setActive(true)
            } catch {
                // Best-effort configuration; AudioQueue/AudioUnit falls back to system defaults.
            }
        }
    }
}

public final class AppDelegate: NSObject, UIApplicationDelegate {
    public static var orientationLock: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad
        ? .all
        : .allButUpsideDown

    private var interruptionObserver: NSObjectProtocol?

    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Keep cold launch completely non-blocking: do NOT activate AVAudioSession on launch
        // (avoids synchronous mediaserverd XPC during launch and avoids interrupting user media
        // before a remote desktop session starts). RemoteSessionView activates audio when needed.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { notification in
            guard let userInfo = notification.userInfo,
                  let typeVal = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal),
                  type == .ended else {
                return
            }
            Task { @MainActor in
                if OrientationManager.shared.isSessionActive {
                    IOSAudioSessionConfigurator.configureLowLatencyPlayback()
                }
            }
        }
        return true
    }

    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }
}
