import Combine
import LocalAuthentication
import SwiftUI

@MainActor final class AppPrivacyLock: ObservableObject, @unchecked Sendable {
    typealias AuthenticationStarter = @MainActor (_ allowsPasscode: Bool,
        _ completion: @escaping @Sendable (Bool, String?) -> Void) -> () -> Void

    @Published private(set) var isUnlocked = false
    @Published private(set) var isPrivacyCovered = false
    @Published var errorMessage: String?
    private enum LifecycleState { case active, inactive, background }
    private var lifecycleState: LifecycleState = .inactive
    private(set) var isAuthenticationInFlight = false
    private var backgroundedAt: Date?
    private var wasUnlockedBeforeInactive = false
    private var wasUnlockedWhenBackgrounded = false
    private var pendingResult: (success: Bool, message: String?)?
    private var shouldAutoAuthenticate = true
    private var authenticationGeneration: UInt64 = 0
    private var cancelAuthentication: (() -> Void)?
    private let startAuthentication: AuthenticationStarter
    private let now: () -> Date

    init(startAuthentication: @escaping AuthenticationStarter = AppPrivacyLock.liveAuthentication,
         now: @escaping () -> Date = Date.init) {
        self.startAuthentication = startAuthentication
        self.now = now
    }

    func configure(enabled: Bool) {
        cancelPendingAuthentication()
        pendingResult = nil
        shouldAutoAuthenticate = enabled
        if enabled { isUnlocked = false }
        else { isUnlocked = true; isPrivacyCovered = false; errorMessage = nil }
    }

    func handleScenePhase(_ phase: ScenePhase, enabled: Bool, graceSeconds: Int, allowsPasscode: Bool) {
        switch phase {
        case .inactive: enteredInactive()
        case .background: enteredBackground()
        case .active: becameActive(enabled: enabled, graceSeconds: graceSeconds, allowsPasscode: allowsPasscode)
        @unknown default: enteredInactive()
        }
    }

    /// `inactive` is also emitted while iOS presents Face ID / device-passcode UI.
    /// Cover protected content, but do not invalidate that system authentication.
    func enteredInactive() {
        guard lifecycleState == .active else { return }
        wasUnlockedBeforeInactive = isUnlocked
        lifecycleState = .inactive
        isPrivacyCovered = true
    }

    func enteredBackground() {
        guard lifecycleState != .background else { return }
        wasUnlockedWhenBackgrounded = lifecycleState == .inactive ? wasUnlockedBeforeInactive : isUnlocked
        backgroundedAt = now()
        lifecycleState = .background
        isPrivacyCovered = true
        pendingResult = nil
        cancelPendingAuthentication()
        shouldAutoAuthenticate = true
    }

    func becameActive(enabled: Bool, graceSeconds: Int, allowsPasscode: Bool) {
        let previousState = lifecycleState
        lifecycleState = .active
        isPrivacyCovered = false
        guard enabled else {
            cancelPendingAuthentication()
            pendingResult = nil
            isUnlocked = true
            errorMessage = nil
            backgroundedAt = nil
            shouldAutoAuthenticate = false
            return
        }
        if let pendingResult {
            self.pendingResult = nil
            apply(pendingResult)
            return
        }
        // The authentication sheet itself caused inactive. Keep the single
        // LAContext alive and wait for its callback; never start a second prompt.
        if isAuthenticationInFlight {
            isUnlocked = false
            return
        }
        if previousState == .inactive && wasUnlockedBeforeInactive {
            isUnlocked = true
            errorMessage = nil
            shouldAutoAuthenticate = false
            return
        }
        let withinGrace = previousState == .background && wasUnlockedWhenBackgrounded && graceSeconds > 0 && backgroundedAt.map {
            now().timeIntervalSince($0) < Double(graceSeconds)
        } == true
        backgroundedAt = nil
        if withinGrace {
            cancelPendingAuthentication()
            isUnlocked = true
            errorMessage = nil
            shouldAutoAuthenticate = false
        } else {
            // Fail closed while a fresh prompt is pending or cancelled.
            isUnlocked = false
            isUnlocked = false
            if shouldAutoAuthenticate { beginAuthentication(allowsPasscode: allowsPasscode) }
        }
    }

    func authenticate(allowsPasscode: Bool) {
        guard lifecycleState == .active else {
            return
        }
        beginAuthentication(allowsPasscode: allowsPasscode)
    }

    private func beginAuthentication(allowsPasscode: Bool) {
        // Repeated taps and active callbacks while the system sheet is visible
        // must not create a second Face ID/passcode request.
        guard !isAuthenticationInFlight else { return }
        shouldAutoAuthenticate = false
        isUnlocked = false
        errorMessage = nil
        pendingResult = nil
        authenticationGeneration &+= 1
        let generation = authenticationGeneration
        isAuthenticationInFlight = true
        cancelAuthentication = startAuthentication(allowsPasscode) { [weak self] success, message in
            Task { @MainActor [weak self] in
                guard let self, self.authenticationGeneration == generation,
                      self.lifecycleState != .background else { return }
                self.cancelAuthentication = nil
                self.isAuthenticationInFlight = false
                let result = (success: success, message: message)
                if self.lifecycleState == .inactive {
                    self.pendingResult = result
                    self.isUnlocked = false
                } else {
                    self.apply(result)
                }
            }
        }
    }

    private func apply(_ result: (success: Bool, message: String?)) {
        isUnlocked = result.success
        errorMessage = result.success ? nil : (result.message ?? "身份验证未完成，请点“验证身份”重试。")
    }

    private func cancelPendingAuthentication() {
        authenticationGeneration &+= 1
        cancelAuthentication?()
        cancelAuthentication = nil
        isAuthenticationInFlight = false
    }

    private static func liveAuthentication(allowsPasscode: Bool,
        completion: @escaping @Sendable (Bool, String?) -> Void) -> () -> Void {
        let context = LAContext()
        context.localizedCancelTitle = "稍后"
        let policy: LAPolicy = allowsPasscode ? .deviceOwnerAuthentication : .deviceOwnerAuthenticationWithBiometrics
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            completion(false, error?.localizedDescription ?? "此设备暂时无法验证身份。")
            return {}
        }
        context.evaluatePolicy(policy, localizedReason: "解锁 Sumi，查看你的账本") { success, evaluationError in
            completion(success, evaluationError?.localizedDescription)
        }
        return { context.invalidate() }
    }
}

/// Neutral app-switcher cover. It deliberately does not say authentication is
/// required because preview privacy and session expiry are separate concerns.
struct SnapshotPrivacyView: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: 12) {
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 42)).foregroundStyle(.indigo)
                Text("Sumi").font(.title2.bold())
                Text("账本预览已隐藏").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct AppLockedView: View {
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 48)).foregroundStyle(.indigo)
            Text("Sumi 已锁定").font(.title2.bold())
            Text("账本内容在后台预览中也会被遮挡。")
                .font(.subheadline).foregroundStyle(.secondary)
            Button("验证身份", action: retry).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }
}

