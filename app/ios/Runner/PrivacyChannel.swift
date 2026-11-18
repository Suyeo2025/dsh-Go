import Flutter
import LocalAuthentication
import UIKit

/// Native privacy controls: protects the app-switcher snapshot and uses the
/// system's device-owner policy (Face ID/Touch ID/passcode) for app lock.
final class PrivacyChannel {
  static let shared = PrivacyChannel()
  private var channel: FlutterMethodChannel?
  private weak var window: UIWindow?
  private var backgroundCover: UIView?
  private var lockCover: UIView?
  private var authenticating = false
  private var isLocked = false
  private var shouldPromptOnActivation = true
  private var hasConnectedScene = false
  private var backgroundedAt: Date?

  private init() {}

  /// The decision is intentionally independent of UIKit and the clock so the
  /// cold-start, grace-period, and already-locked cases are easy to reason about.
  static func requiresAuthentication(
    appLockEnabled: Bool,
    isColdStart: Bool,
    alreadyLocked: Bool,
    backgroundDuration: TimeInterval?
  ) -> Bool {
    guard appLockEnabled else { return false }
    if alreadyLocked || isColdStart || backgroundDuration == nil { return true }
    return backgroundDuration! >= 60
  }

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dsh/privacy", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterError(code: "unavailable", message: nil, details: nil)); return }
      switch call.method {
      case "setBackgroundMask":
        let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? true
        UserDefaults.standard.set(enabled, forKey: "privacy_background_mask_v1")
        result(nil)
      case "setAppLock":
        let enabled = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? false
        UserDefaults.standard.set(enabled, forKey: "privacy_app_lock_v1")
        if !enabled {
          self.isLocked = false
          self.shouldPromptOnActivation = true
          self.removeLockCover()
        }
        result(nil)
      case "canAuthenticate":
        let context = LAContext()
        var error: NSError?
        result(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      case "authenticate":
        self.authenticate { result($0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Called after Flutter's scene/window is created, but before it is shown.
  func sceneConnected(window: UIWindow?) {
    self.window = window
    guard !hasConnectedScene else { return }
    hasConnectedScene = true
    prepareForForeground(isColdStart: true)
  }

  func showBackgroundCover(in window: UIWindow?) {
    guard !authenticating,
          !isLocked,
          UserDefaults.standard.object(forKey: "privacy_background_mask_v1") as? Bool ?? true,
          let window,
          backgroundCover == nil else { return }
    let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    blur.accessibilityViewIsModal = true
    blur.frame = window.bounds
    blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    let identity = UILabel()
    identity.text = "DSH Go"
    identity.font = .systemFont(ofSize: 22, weight: .semibold)
    identity.textColor = .secondaryLabel
    identity.textAlignment = .center
    identity.translatesAutoresizingMaskIntoConstraints = false
    blur.contentView.addSubview(identity)
    NSLayoutConstraint.activate([
      identity.centerXAnchor.constraint(equalTo: blur.contentView.centerXAnchor),
      identity.centerYAnchor.constraint(equalTo: blur.contentView.centerYAnchor),
    ])
    window.addSubview(blur)
    backgroundCover = blur
  }

  func removeBackgroundCover() {
    backgroundCover?.removeFromSuperview()
    backgroundCover = nil
  }

  func sceneWillEnterForeground(window: UIWindow?) {
    self.window = window
    guard !authenticating else { return }
    let duration = backgroundedAt.map { Date().timeIntervalSince($0) }
    backgroundedAt = nil
    prepareForForeground(isColdStart: false, backgroundDuration: duration)
    if isLocked { shouldPromptOnActivation = true }
  }

  func sceneDidEnterBackground() {
    guard !authenticating else { return }
    backgroundedAt = Date()
  }

  /// Activation must never clear an existing lock; a cancelled prompt leaves
  /// the lock screen in place until the user explicitly tries again.
  func sceneDidBecomeActive() {
    guard !authenticating else { return }
    if isLocked {
      showLockCover()
      guard shouldPromptOnActivation else { return }
      shouldPromptOnActivation = false
      authenticateForUnlock()
      return
    }
    removeBackgroundCover()
  }

  func sceneWillResignActive(in window: UIWindow?) {
    guard !authenticating else { return }
    showBackgroundCover(in: window)
  }

  private func prepareForForeground(isColdStart: Bool, backgroundDuration: TimeInterval? = nil) {
    let enabled = UserDefaults.standard.bool(forKey: "privacy_app_lock_v1")
    guard Self.requiresAuthentication(
      appLockEnabled: enabled,
      isColdStart: isColdStart,
      alreadyLocked: isLocked,
      backgroundDuration: backgroundDuration
    ) else { return }
    isLocked = true
    shouldPromptOnActivation = true
    showLockCover()
  }

  private func authenticateForUnlock() {
    authenticate { [weak self] success in
      guard let self else { return }
      if success {
        self.isLocked = false
        self.shouldPromptOnActivation = true
        self.backgroundedAt = nil
        self.removeLockCover()
        self.removeBackgroundCover()
      } else {
        self.shouldPromptOnActivation = false
        self.showLockCover()
      }
    }
  }

  @objc private func unlockPressed() {
    guard isLocked, !authenticating else { return }
    shouldPromptOnActivation = false
    authenticateForUnlock()
  }

  private func showLockCover() {
    guard let window, lockCover == nil else { return }
    window.endEditing(true)
    let view = UIView(frame: window.bounds)
    view.accessibilityViewIsModal = true
    view.backgroundColor = .systemBackground
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    let label = UILabel()
    label.text = "DSH Go"
    label.font = .systemFont(ofSize: 24, weight: .semibold)
    label.textColor = .label
    label.translatesAutoresizingMaskIntoConstraints = false
    let button = UIButton(type: .system)
    button.setTitle(NSLocalizedString("privacy.unlock", comment: "Unlock app button"), for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
    button.addTarget(self, action: #selector(unlockPressed), for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(label)
    view.addSubview(button)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -24),
      button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 24),
    ])
    window.addSubview(view)
    lockCover = view
  }

  private func removeLockCover() {
    lockCover?.removeFromSuperview()
    lockCover = nil
  }

  private func authenticate(_ completion: @escaping (Bool) -> Void) {
    guard !authenticating else { completion(false); return }
    authenticating = true
    let context = LAContext()
    context.localizedCancelTitle = NSLocalizedString("privacy.cancel", comment: "Cancel authentication")
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: NSLocalizedString("privacy.authReason", comment: "Authentication reason")) { [weak self] success, _ in
      DispatchQueue.main.async {
        self?.authenticating = false
        completion(success)
      }
    }
  }
}
