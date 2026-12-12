import Foundation
import PolarFlowCore

/// Konfiguracja wczytywana z Info.plist (wartości wstrzykiwane z Config/Secrets.xcconfig).
enum AppConfig {
    static let callbackScheme = "polarflow2health"
    static let redirectURI = "\(callbackScheme)://oauth-callback"
    static let backgroundTaskID = "pl.polarflow2health.refresh"

    static var credentials: PolarClientCredentials {
        let info = Bundle.main.infoDictionary ?? [:]
        return PolarClientCredentials(
            clientID: (info["PolarClientID"] as? String) ?? "",
            clientSecret: (info["PolarClientSecret"] as? String) ?? "",
            redirectURI: redirectURI
        )
    }
}

/// Ustawienia użytkownika – czytane także przez zadanie w tle, więc trzymane w UserDefaults.
enum SyncSettings {
    static let includeContinuousKey = "sync.includeContinuous"
    static let includeExercisesKey = "sync.includeExercises"
    static let initialLookbackKey = "sync.initialLookbackDays"
    static let backgroundEnabledKey = "sync.backgroundEnabled"
    static let includeRRKey = "sync.includeRRIntervals"
    static let includeExerciseSDNNKey = "sync.includeExerciseSDNN"
    static let includeNightlyRMSSDKey = "sync.includeNightlyRMSSD"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            includeContinuousKey: true,
            includeExercisesKey: true,
            initialLookbackKey: 7,
            backgroundEnabledKey: true,
            includeRRKey: true,
            includeExerciseSDNNKey: true,
            includeNightlyRMSSDKey: false,
        ])
    }

    static var options: SyncOptions {
        let d = UserDefaults.standard
        var o = SyncOptions()
        o.includeContinuous = d.bool(forKey: includeContinuousKey)
        o.includeExercises = d.bool(forKey: includeExercisesKey)
        o.includeRRIntervals = d.bool(forKey: includeRRKey)
        o.includeExerciseSDNN = d.bool(forKey: includeExerciseSDNNKey)
        o.includeNightlyRMSSD = d.bool(forKey: includeNightlyRMSSDKey)
        o.initialLookbackDays = min(max(d.integer(forKey: initialLookbackKey), 1), 28)
        o.timeZone = .current
        return o
    }

    static var backgroundEnabled: Bool {
        UserDefaults.standard.bool(forKey: backgroundEnabledKey)
    }
}
