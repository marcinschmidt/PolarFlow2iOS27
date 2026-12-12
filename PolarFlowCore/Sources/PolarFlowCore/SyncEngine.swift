import Foundation

/// Miejsce docelowe danych – w aplikacji HealthKit, w testach atrapa.
/// `version` musi rosnąć przy każdej aktualizacji tego samego identyfikatora
/// (HKMetadataKeySyncVersion).
public protocol HealthDataSink: Sendable {
    func save(_ batch: HeartRateBatch, version: Int) async throws
    func saveHeartbeats(_ batch: HeartbeatBatch, version: Int) async throws
    func saveHRV(_ batch: HRVBatch, version: Int) async throws
}

/// Trwały stan synchronizacji (co już zostało wysłane do Zdrowia).
public struct SyncState: Codable, Sendable, Equatable {
    /// klucz grupy (dzień/trening) -> liczba elementów zapisanych ostatnio
    /// (pozwala pominąć niezmienione dane).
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
    /// Odstępy RR z treningów jako HKHeartbeatSeriesSample.
    public var includeRRIntervals: Bool = true
    /// SDNN (5-min okna) liczone z RR treningów -> HRV (SDNN).
    public var includeExerciseSDNN: Bool = true
    /// Nocne RMSSD z Nightly Recharge zapisywane w typie HRV (SDNN) z oznaczeniem w metadanych.
    public var includeNightlyRMSSD: Bool = false
    /// Limit uderzeń w jednej serii (HKHeartbeatSeriesBuilder.maximumCount).
    public var maxBeatsPerSeries: Int = 1000
    /// Ile dni wstecz pobierać tętno całodobowe przy pierwszej synchronizacji.
    public var initialLookbackDays: Int = 7
    /// Ile ostatnich dni zawsze odświeżać (dane z zegarka docierają z opóźnieniem).
    public var refreshWindowDays: Int = 2
    /// Twardy limit wstecz (AccessLink trzyma dane treningów 30 dni, Nightly Recharge 28).
    public var maxLookbackDays: Int = 28
    public var timeZone: TimeZone = .current

    public init() {}

    var needsExerciseList: Bool { includeExercises || includeRRIntervals || includeExerciseSDNN }
}

public struct SyncReport: Sendable, Equatable {
    public var continuousDaysSaved = 0
    public var exercisesSaved = 0
    public var pointsSaved = 0
    public var rrBeatsSaved = 0
    public var hrvSamplesSaved = 0
    public var skippedUnchanged = 0
    public var warnings: [String] = []

    public init() {}

    public var summary: String {
        if pointsSaved == 0 && rrBeatsSaved == 0 && hrvSamplesSaved == 0 {
            return "Brak nowych danych."
        }
        var parts: [String] = []
        if pointsSaved > 0 {
            parts.append("tętno: \(pointsSaved) pomiarów (dni: \(continuousDaysSaved), treningi: \(exercisesSaved))")
        }
        if rrBeatsSaved > 0 { parts.append("RR: \(rrBeatsSaved) uderzeń") }
        if hrvSamplesSaved > 0 { parts.append("HRV: \(hrvSamplesSaved) próbek") }
        return "Zapisano – " + parts.joined(separator: "; ") + "."
    }
}

/// Logika synchronizacji Polar AccessLink -> HealthDataSink, niezależna od UIKit/HealthKit.
public actor SyncEngine {
    public typealias Fetcher = PolarDataFetching

    let fetcher: Fetcher
    let sink: HealthDataSink
    let store: SyncStateStore
    let now: @Sendable () -> Date

    public init(fetcher: Fetcher, sink: HealthDataSink, store: SyncStateStore,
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

        // Tętno całodobowe
        if options.includeContinuous {
            for day in Self.daysToFetch(lastSync: state.lastSuccessfulSync, now: now(), options: options) {
                try Task.checkCancellation()
                guard let payload = try await fetcher.continuousHeartRate(date: day, token: token),
                      let batch = HeartRateConversion.batch(from: payload, polarUserID: token.userID,
                                                            timeZone: options.timeZone) else { continue }
                if state.savedPointCounts[batch.syncIdentifier] == batch.points.count {
                    report.skippedUnchanged += 1
                } else {
                    try await sink.save(batch, version: version)
                    // zapis stanu po każdej grupie: przerwana synchronizacja nie traci postępu
                    state.savedPointCounts[batch.syncIdentifier] = batch.points.count
                    store.save(state)
                    report.continuousDaysSaved += 1
                    report.pointsSaved += batch.points.count
                }
            }
        }

        // Treningi: tętno, RR, SDNN
        if options.needsExerciseList {
            let exercises = try await fetcher.exercises(token: token)
            for exercise in exercises {
                try Task.checkCancellation()

                if options.includeExercises {
                    if let batch = HeartRateConversion.batch(from: exercise) {
                        if state.savedPointCounts[batch.syncIdentifier] == batch.points.count {
                            report.skippedUnchanged += 1
                        } else {
                            try await sink.save(batch, version: version)
                            // zapis stanu po każdej grupie: przerwana synchronizacja nie traci postępu
                            state.savedPointCounts[batch.syncIdentifier] = batch.points.count
                            store.save(state)
                            report.exercisesSaved += 1
                            report.pointsSaved += batch.points.count
                        }
                    } else if exercise.samples?.contains(where: { $0.sampleType == PolarExercise.heartRateSampleType }) != true {
                        report.warnings.append("Trening \(exercise.id) nie zawiera próbek tętna.")
                    }
                }

                if options.includeRRIntervals,
                   let batch = RRConversion.heartbeatBatch(from: exercise, maxBeatsPerSeries: options.maxBeatsPerSeries) {
                    if state.savedPointCounts[batch.groupKey] == batch.beatCount {
                        report.skippedUnchanged += 1
                    } else {
                        try await sink.saveHeartbeats(batch, version: version)
                        // zapis stanu po każdej grupie: przerwana synchronizacja nie traci postępu
                        state.savedPointCounts[batch.groupKey] = batch.beatCount
                        store.save(state)
                        report.rrBeatsSaved += batch.beatCount
                        if batch.droppedAfterSignalLoss > 0 {
                            report.warnings.append("Trening \(exercise.id): pominięto \(batch.droppedAfterSignalLoss) uderzeń RR po utracie sygnału (nieznany czas przerwy).")
                        }
                    }
                }

                if options.includeExerciseSDNN, let batch = RRConversion.sdnnBatch(from: exercise) {
                    if state.savedPointCounts[batch.groupKey] == batch.samples.count {
                        report.skippedUnchanged += 1
                    } else {
                        try await sink.saveHRV(batch, version: version)
                        // zapis stanu po każdej grupie: przerwana synchronizacja nie traci postępu
                        state.savedPointCounts[batch.groupKey] = batch.samples.count
                        store.save(state)
                        report.hrvSamplesSaved += batch.samples.count
                    }
                }
            }
        }

        // Nocne RMSSD (Nightly Recharge)
        if options.includeNightlyRMSSD {
            let recharges = try await fetcher.nightlyRecharges(token: token)
            for recharge in recharges {
                try Task.checkCancellation()
                guard let batch = RRConversion.rmssdBatch(from: recharge, polarUserID: token.userID,
                                                          timeZone: options.timeZone) else { continue }
                if state.savedPointCounts[batch.groupKey] == batch.samples.count {
                    report.skippedUnchanged += 1
                } else {
                    try await sink.saveHRV(batch, version: version)
                    // zapis stanu po każdej grupie: przerwana synchronizacja nie traci postępu
                    state.savedPointCounts[batch.groupKey] = batch.samples.count
                    store.save(state)
                    report.hrvSamplesSaved += batch.samples.count
                }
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

    /// Prefiksy kluczy, których ostatni człon to data "yyyy-MM-dd".
    static let datedKeyPrefixes = ["polarflow.continuous-hr.", "polarflow.recharge-hrv."]

    /// Usuwa wpisy starsze niż okno danych, żeby stan nie rósł bez końca.
    static func prune(_ state: inout SyncState, now: Date, options: SyncOptions) {
        let cutoff = now.addingTimeInterval(-Double(options.maxLookbackDays + 35) * 86_400)
        let cutoffDay = HeartRateConversion.dayString(cutoff, timeZone: options.timeZone)
        state.savedPointCounts = state.savedPointCounts.filter { key, _ in
            guard datedKeyPrefixes.contains(where: key.hasPrefix),
                  let day = key.split(separator: ".").last else { return true }
            return String(day) >= cutoffDay
        }
    }
}

/// Wycinek PolarAPIClient potrzebny silnikowi synchronizacji.
public protocol PolarDataFetching: Sendable {
    func continuousHeartRate(date: String, token: PolarToken) async throws -> ContinuousHeartRateDay?
    func exercises(token: PolarToken) async throws -> [PolarExercise]
    func nightlyRecharges(token: PolarToken) async throws -> [NightlyRecharge]
}

extension PolarAPIClient: PolarDataFetching {}
