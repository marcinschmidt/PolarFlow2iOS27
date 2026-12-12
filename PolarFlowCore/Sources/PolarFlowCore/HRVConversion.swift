import Foundation

// MARK: - Nightly Recharge model

/// Element z GET /v3/users/nightly-recharge (lista z 28 dni, klucz "recharges")
/// lub GET /v3/users/nightly-recharge/{date}.
public struct NightlyRecharge: Codable, Sendable, Equatable {
    /// "Result date" – data poranka, w którym zakończył się sen.
    public let date: String
    public let heartRateAvg: Int?
    /// Średni odstęp RR (ms) w 4-godzinnym oknie zaczynającym się 30 min po zaśnięciu.
    public let beatToBeatAvg: Int?
    /// Średnie RMSSD (ms) w tym samym oknie.
    public let heartRateVariabilityAvg: Int?
    /// 5-minutowe średnie RMSSD (ms), klucze "HH:mm".
    public let hrvSamples: [String: Double]

    enum CodingKeys: String, CodingKey {
        case date
        case heartRateAvg = "heart_rate_avg"
        case beatToBeatAvg = "beat_to_beat_avg"
        case heartRateVariabilityAvg = "heart_rate_variability_avg"
        case hrvSamples = "hrv_samples"
    }

    public init(date: String, heartRateAvg: Int? = nil, beatToBeatAvg: Int? = nil,
                heartRateVariabilityAvg: Int? = nil, hrvSamples: [String: Double]) {
        self.date = date
        self.heartRateAvg = heartRateAvg
        self.beatToBeatAvg = beatToBeatAvg
        self.heartRateVariabilityAvg = heartRateVariabilityAvg
        self.hrvSamples = hrvSamples
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        heartRateAvg = try c.decodeIfPresent(Int.self, forKey: .heartRateAvg)
        beatToBeatAvg = try c.decodeIfPresent(Int.self, forKey: .beatToBeatAvg)
        heartRateVariabilityAvg = try c.decodeIfPresent(Int.self, forKey: .heartRateVariabilityAvg)
        hrvSamples = try c.decodeIfPresent([String: Double].self, forKey: .hrvSamples) ?? [:]
    }
}

public struct NightlyRechargeList: Codable, Sendable {
    public let recharges: [NightlyRecharge]
}

// MARK: - Output types

/// Seria uderzeń serca dla HKHeartbeatSeriesBuilder.
public struct HeartbeatSeries: Sendable, Equatable {
    public struct Beat: Sendable, Equatable {
        /// Sekundy od `startDate` serii.
        public let offset: TimeInterval
        /// true, gdy poprzedzający odstęp został odrzucony jako artefakt.
        public let precededByGap: Bool
    }

    public let syncIdentifier: String
    public let startDate: Date
    public let beats: [Beat]

    public var endDate: Date { startDate.addingTimeInterval(beats.last?.offset ?? 0) }
}

public struct HeartbeatBatch: Sendable, Equatable {
    /// Klucz w SyncState (cały trening).
    public let groupKey: String
    public let series: [HeartbeatSeries]
    public let deviceName: String?
    public let title: String
    /// Uderzenia pominięte, bo wystąpiły po przerwie sygnału o nieznanej długości.
    public let droppedAfterSignalLoss: Int

    public var beatCount: Int { series.reduce(0) { $0 + $1.beats.count } }
}

public enum HRVMetric: String, Sendable {
    case sdnn = "SDNN"
    case rmssd = "RMSSD"
}

public struct HRVSample: Sendable, Equatable {
    public enum Context: String, Sendable {
        case exercise
        case sleep
    }

    public let syncIdentifier: String
    public let startDate: Date
    public let endDate: Date
    /// Wartość w milisekundach.
    public let milliseconds: Double
    /// Faktyczna miara. HealthKit ma tylko typ SDNN; RMSSD jest oznaczane w metadanych.
    public let metric: HRVMetric
    public let context: Context
    /// Liczba odstępów NN użytych do obliczenia (nil, gdy wartość pochodzi z Polar).
    public let nnCount: Int?
    /// RMSSD z tego samego okna (dla próbek SDNN liczonych z RR) – do metadanych.
    public let rmssdMilliseconds: Double?
}

public struct HRVBatch: Sendable, Equatable {
    public let groupKey: String
    public let samples: [HRVSample]
    public let deviceName: String?
}

// MARK: - Conversion

public enum RRConversion {
    /// Fizjologicznie możliwy odstęp RR (ms): 30–240 bpm.
    public static let plausibleRR: ClosedRange<Double> = 250...2000
    /// Maksymalna zmiana względem poprzedniego odstępu dopuszczona w NN (filtr 20%).
    public static let maxRelativeChange = 0.20
    /// Polar nie dokumentuje kodu RR w tabeli; RR to jedyna próbka z recording-rate == null.
    public static let rrSampleTypeCode = "11"

    public struct TimelineEntry: Sendable, Equatable {
        /// Czas uderzenia kończącego odstęp, w sekundach od startu treningu.
        public let time: TimeInterval
        public let rr: Double
        public let plausible: Bool
    }

    public static func rrSample(in exercise: PolarExercise) -> PolarExercise.Sample? {
        let samples = exercise.samples ?? []
        return samples.first(where: { $0.sampleType == rrSampleTypeCode })
            ?? samples.first(where: { $0.recordingRate == nil && $0.sampleType != PolarExercise.heartRateSampleType })
    }

    /// Odtwarza oś czasu uderzeń przez sumowanie kolejnych odstępów RR.
    /// Wartość pusta/null oznacza utratę sygnału o nieznanej długości – dalszych uderzeń
    /// nie da się umieścić w czasie, więc są pomijane (zwracana jest ich liczba).
    public static func timeline(fromRRData data: String) -> (entries: [TimelineEntry], droppedAfterSignalLoss: Int) {
        var entries: [TimelineEntry] = []
        var elapsed: TimeInterval = 0
        let values = data.split(separator: ",", omittingEmptySubsequences: false)
        for (index, raw) in values.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard let rr = Double(trimmed), rr > 0 else {
                let remaining = values[(index + 1)...].filter { Double($0.trimmingCharacters(in: .whitespaces)) != nil }.count
                return (entries, remaining)
            }
            elapsed += rr / 1000
            entries.append(TimelineEntry(time: elapsed, rr: rr, plausible: plausibleRR.contains(rr)))
        }
        return (entries, 0)
    }

    // MARK: Heartbeat series (RR → HKHeartbeatSeriesSample)

    public static func heartbeatBatch(
        from exercise: PolarExercise,
        windowSeconds: TimeInterval = 300,
        maxBeatsPerSeries: Int = 1000
    ) -> HeartbeatBatch? {
        guard let start = HeartRateConversion.exerciseStartDate(exercise),
              let sample = rrSample(in: exercise) else { return nil }
        let (entries, dropped) = timeline(fromRRData: sample.data)

        // Grupowanie w okna czasowe; w obrębie okna dodatkowy podział wg limitu HealthKit.
        var series: [HeartbeatSeries] = []
        var currentWindow = -1
        var part = 0
        var windowStartTime: TimeInterval = 0
        var beats: [HeartbeatSeries.Beat] = []
        var previousWasArtifact = false

        func flush() {
            guard !beats.isEmpty else { return }
            series.append(HeartbeatSeries(
                syncIdentifier: "polarflow.exercise-rr.\(exercise.id).\(currentWindow).\(part)",
                startDate: start.addingTimeInterval(windowStartTime),
                beats: beats))
            beats = []
        }

        for entry in entries {
            guard entry.plausible else {
                previousWasArtifact = true
                continue
            }
            let window = Int(entry.time / windowSeconds)
            if window != currentWindow {
                flush()
                currentWindow = window
                part = 0
                windowStartTime = Double(window) * windowSeconds
            } else if beats.count >= maxBeatsPerSeries {
                flush()
                part += 1
                windowStartTime = entry.time
            }
            beats.append(.init(offset: entry.time - windowStartTime,
                               precededByGap: previousWasArtifact && !beats.isEmpty))
            previousWasArtifact = false
        }
        flush()

        guard !series.isEmpty else { return nil }
        let sport = exercise.detailedSportInfo ?? exercise.sport ?? "Trening"
        return HeartbeatBatch(
            groupKey: "polarflow.exercise-rr.\(exercise.id)",
            series: series,
            deviceName: exercise.device,
            title: sport,
            droppedAfterSignalLoss: dropped
        )
    }

    // MARK: SDNN from RR (exercise)

    /// SDNN w oknach `windowSeconds` (domyślnie 5 min – standard krótkoterminowy).
    /// Okno jest pomijane, gdy odstępy NN pokrywają mniej niż `minCoverage` jego długości.
    public static func sdnnBatch(
        from exercise: PolarExercise,
        windowSeconds: TimeInterval = 300,
        minCoverage: Double = 0.8
    ) -> HRVBatch? {
        guard let start = HeartRateConversion.exerciseStartDate(exercise),
              let sample = rrSample(in: exercise) else { return nil }
        let entries = timeline(fromRRData: sample.data).entries

        var byWindow: [Int: [Double]] = [:]
        // Kwadraty różnic tylko dla par NN, które są bezpośrednio kolejnymi uderzeniami.
        var squaredDiffs: [Int: [Double]] = [:]
        var previous: Double?          // poprzedni odstęp wiarygodny (do filtra 20%)
        var previousAcceptedNN: Double? // poprzedni NN, jeśli był bezpośrednio przed bieżącym
        for entry in entries {
            guard entry.plausible else { previous = nil; previousAcceptedNN = nil; continue }
            defer { previous = entry.rr }
            if let prev = previous, abs(entry.rr - prev) / prev > maxRelativeChange {
                previousAcceptedNN = nil
                continue
            }
            let window = Int(entry.time / windowSeconds)
            byWindow[window, default: []].append(entry.rr)
            if let p = previousAcceptedNN {
                squaredDiffs[window, default: []].append((entry.rr - p) * (entry.rr - p))
            }
            previousAcceptedNN = entry.rr
        }

        let samples: [HRVSample] = byWindow.keys.sorted().compactMap { window in
            let nn = byWindow[window]!
            guard nn.reduce(0, +) / 1000 >= windowSeconds * minCoverage,
                  let sd = sdnn(nn) else { return nil }
            let diffs = squaredDiffs[window] ?? []
            let windowRMSSD = diffs.isEmpty ? nil : (diffs.reduce(0, +) / Double(diffs.count)).squareRoot()
            let windowStart = start.addingTimeInterval(Double(window) * windowSeconds)
            return HRVSample(
                syncIdentifier: "polarflow.exercise-sdnn.\(exercise.id).\(window)",
                startDate: windowStart,
                endDate: windowStart.addingTimeInterval(windowSeconds),
                milliseconds: sd,
                metric: .sdnn,
                context: .exercise,
                nnCount: nn.count,
                rmssdMilliseconds: windowRMSSD
            )
        }
        guard !samples.isEmpty else { return nil }
        return HRVBatch(groupKey: "polarflow.exercise-sdnn.\(exercise.id)", samples: samples,
                        deviceName: exercise.device)
    }

    // MARK: RMSSD from Nightly Recharge

    /// 5-minutowe RMSSD z Nightly Recharge. Klucze "HH:mm" nie zawierają daty:
    /// godziny ≥ 12:00 przypisywane są do dnia poprzedzającego `date` (zasypianie wieczorem).
    public static func rmssdBatch(
        from recharge: NightlyRecharge,
        polarUserID: Int,
        timeZone: TimeZone,
        sampleSeconds: TimeInterval = 300
    ) -> HRVBatch? {
        guard let morning = HeartRateConversion.parseDay(recharge.date, timeZone: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let evening = calendar.date(byAdding: .day, value: -1, to: morning) else { return nil }

        let samples: [HRVSample] = recharge.hrvSamples.compactMap { key, value in
            guard value > 0, let seconds = HeartRateConversion.secondsSinceMidnight(key) else { return nil }
            let base = seconds >= 12 * 3600 ? evening : morning
            guard let date = calendar.date(byAdding: DateComponents(second: seconds), to: base) else { return nil }
            let compact = key.replacingOccurrences(of: ":", with: "")
            return HRVSample(
                syncIdentifier: "polarflow.recharge-rmssd.\(polarUserID).\(recharge.date).\(compact)",
                startDate: date,
                endDate: date.addingTimeInterval(sampleSeconds),
                milliseconds: value,
                metric: .rmssd,
                context: .sleep,
                nnCount: nil,
                rmssdMilliseconds: value
            )
        }
        .sorted { $0.startDate < $1.startDate }

        guard !samples.isEmpty else { return nil }
        return HRVBatch(groupKey: "polarflow.recharge-hrv.\(polarUserID).\(recharge.date)",
                        samples: samples, deviceName: nil)
    }

    // MARK: Statistics

    /// Odchylenie standardowe NN (estymator z n−1), ms.
    public static func sdnn(_ nn: [Double]) -> Double? {
        guard nn.count >= 2 else { return nil }
        let mean = nn.reduce(0, +) / Double(nn.count)
        let variance = nn.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(nn.count - 1)
        return variance.squareRoot()
    }

    /// Pierwiastek ze średniej kwadratów kolejnych różnic, ms.
    public static func rmssd(_ nn: [Double]) -> Double? {
        guard nn.count >= 2 else { return nil }
        var sum = 0.0
        for i in 1..<nn.count {
            let d = nn[i] - nn[i - 1]
            sum += d * d
        }
        return (sum / Double(nn.count - 1)).squareRoot()
    }
}
