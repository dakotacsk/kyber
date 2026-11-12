import Foundation

/// Loads and saves `KyberSettings` in UserDefaults. Saves are debounced by 500 ms.
@MainActor
public final class SettingsStore {
    public static let key = "kyber.settings"

    private let defaults: UserDefaults
    private var pending: DispatchWorkItem?
    private var latest: KyberSettings?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> KyberSettings {
        guard let data = defaults.data(forKey: SettingsStore.key),
              let decoded = try? JSONDecoder().decode(KyberSettings.self, from: data) else {
            return KyberSettings()
        }
        return decoded.sanitized()
    }

    public func save(_ settings: KyberSettings) {
        latest = settings
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    public func saveNow() {
        pending?.cancel()
        pending = nil
        guard let settings = latest, let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: SettingsStore.key)
        latest = nil
    }
}
