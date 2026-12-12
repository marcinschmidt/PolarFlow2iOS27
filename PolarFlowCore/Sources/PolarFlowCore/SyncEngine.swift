import Foundation

/// Miejsce docelowe danych – w aplikacji HealthKit, w testach atrapa.
public protocol HeartRateSink: Sendable {
    /// Zapisuje batch jako jedną serię. `version` musi rosnąć przy każdej
    /// aktualizacji tego samego `syncIdentifier` (HKMetadataKeySyncVersion).
    func save(_ batch: HeartRateBatch, version: Int) async throws
}

/// Trwały stan synchronizacji (co już zostało wysłane do Zdrowia).
public struct SyncState: Codable, Sendable, Equatable {
    /// syncIdentifier -> liczba punktów zapisanych ostatnio (pozwala pominąć niezmienione dni).
    public var savedPointCounts: [String: Int] = [:]
    public var lastSuccessfulSync: Date?

    public init() {}
}

public protocol SyncStateStore: Sendable {
    func load() -> SyncState
    func save(_ state: SyncState)
}

public struct SyncOptions: Sendable {
    public var includeContinuous: Bool = true
    public var includeExercises: Bool = true
    /// Ile dni wstecz pobierać tętno całodobowe przy pierwszej synchronizacji.
    public var initialLookbackDays: Int = 7
    /// Ile ostatnich dni zawsze odświeżać (dane z zegarka docierają z opóźnieniem).
    public var refreshWindowDays: Int = 2
    /// Twardy limit wstecz (AccessLink trzyma dane treningów 30 dni).
    public var maxLookbackDays: Int = 28
    public var timeZone: TimeZone = .current

    public init() {}
}

public struct SyncReport: Sendable, Equatable {
    public var continuousDaysSaved = 0
    public var exercisesSaved = 0
    public var pointsSaved = 0
    public var skippedUnchanged = 0
    public var warnings: [String] = []

    public init() {}

    public var summary: String {
        if pointsSaved == 0 {
            return "Brak nowych danych tętna."
        }
        return "Zapisano \(pointsSaved) pomiarów (dni: \(continuousDaysSaved), treningi: \(exercisesSaved))."
    }
}

/// Logika synchronizacji Polar AccessLink -> HeartRateSink, niezależna od UIKit/HealthKit.
public actor SyncEngine {
    public typealias Fetcher = PolarDataFetching

    let fetcher: Fetcher
    let sink: HeartRateSink
    let store: SyncStateStore
    let now: @Sendable () -> Date

    public init(fetcher: Fetcher, sink: HeartRateSink, store: SyncStateStore,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.fetcher = fetcher
        self.sink = sink
        self.store = store
        self.now = now
    }

    public func sync(token: PolarToken, options: SyncOptions = SyncOptions()) async throws -> SyncReport {
        var state = store.load()
        var report = SyncReport()
        let version = Int(now().timeIntervalSince1970)

        if options.includeContinuous {
            for day in Self.daysToFetch(lastSync: state.lastSuccessfulSync, now: now(), options: options) {
                try Task.checkCancellation()
                guard let payload = try await fetcher.continuousHeartRate(date: day, token: token),
                      let batch = HeartRateConversion.batch(from: payload, polarUserID: token.userID,
                                                            timeZone: options.timeZone) else { continue }
                if state.savedPointCounts[batch.syncIdentifier] == batch.points.count {
                    report.skippedUnchanged += 1
                    continue
                }
                try await sink.save(batch, version: version)
                state.savedPointCounts[batch.syncIdentifier] = batch.points.count
                store.save(state) // zapis po każdym dniu: przerwana synchronizacja nie traci postępu
                report.continuousDaysSaved += 1
                report.pointsSaved += batch.points.count
            }
        }

        if options.includeExercises {
            let exercises = try await fetcher.exercises(token: token)
            for exercise in exercises {
                try Task.checkCancellation()
                guard let batch = HeartRateConversion.batch(from: exercise) else {
                    if exercise.samples?.contains(where: { $0.sampleType == PolarExercise.heartRateSampleType }) != true {
                        report.warnings.append("Trening \(exercise.id) nie zawiera próbek tętna.")
                    }
                    continue
                }
                if state.savedPointCounts[batch.syncIdentifier] == batch.points.count {
                    report.skippedUnchanged += 1
                    continue
                }
                try await sink.save(batch, version: version)
                state.savedPointCounts[batch.syncIdentifier] = batch.points.count
                store.save(state)
                report.exercisesSaved += 1
                report.pointsSaved += batch.points.count
            }
        }

        state.lastSuccessfulSync = now()
        Self.prune(&state, now: now(), options: options)
        store.save(state)
        return report
    }

    /// Daty "yyyy-MM-dd" do pobrania, od najstarszej do dzisiejszej.
    public static func daysToFetch(lastSync: Date?, now: Date, options: SyncOptions) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = options.timeZone
        let today = calendar.startOfDay(for: now)

        let lookback: Int
        if let lastSync {
            let lastDay = calendar.startOfDay(for: lastSync)
            let gap = calendar.dateComponents([.day], from: lastDay, to: today).day ?? 0
            lookback = max(gap, options.refreshWindowDays - 1)
        } else {
            lookback = options.initialLookbackDays - 1
        }
        let clamped = min(max(lookback, 0), options.maxLookbackDays)

        return (0...clamped).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today)
                .map { HeartRateConversion.dayString($0, timeZone: options.timeZone) }
        }
    }

    /// Usuwa wpisy starsze niż okno danych, żeby stan nie rósł bez końca.
    static func prune(_ state: inout SyncState, now: Date, options: SyncOptions) {
        let cutoff = now.addingTimeInterval(-Double(options.maxLookbackDays + 35) * 86_400)
        let cutoffDay = HeartRateConversion.dayString(cutoff, timeZone: options.timeZone)
        state.savedPointCounts = state.savedPointCounts.filter { key, _ in
            guard key.hasPrefix("polarflow.continuous-hr."),
                  let day = key.split(separator: ".").last else { return true }
            return String(day) >= cutoffDay
        }
    }
}

/// Wycinek PolarAPIClient potrzebny silnikowi synchronizacji.
public protocol PolarDataFetching: Sendable {
    func continuousHeartRate(date: String, token: PolarToken) async throws -> ContinuousHeartRateDay?
    func exercises(token: PolarToken) async throws -> [PolarExercise]
}

extension PolarAPIClient: PolarDataFetching {}
