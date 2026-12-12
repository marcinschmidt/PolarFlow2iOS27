import Foundation

/// Pojedynczy pomiar tętna gotowy do zapisu w HealthKit.
public struct HeartRatePoint: Sendable, Equatable {
    public let date: Date
    public let bpm: Double

    public init(date: Date, bpm: Double) {
        self.date = date
        self.bpm = bpm
    }
}

/// Zestaw pomiarów zapisywany jako jedna seria HealthKit (HKQuantitySeriesSampleBuilder).
/// `syncIdentifier` trafia do HKMetadataKeySyncIdentifier, dzięki czemu ponowna
/// synchronizacja tego samego dnia/treningu zastępuje poprzednią serię zamiast ją dublować.
public struct HeartRateBatch: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case continuous
        case exercise
    }

    public let kind: Kind
    public let syncIdentifier: String
    public let points: [HeartRatePoint]
    public let deviceName: String?
    public let title: String

    public var startDate: Date? { points.first?.date }
    public var endDate: Date? { points.last?.date }

    public init(kind: Kind, syncIdentifier: String, points: [HeartRatePoint], deviceName: String?, title: String) {
        self.kind = kind
        self.syncIdentifier = syncIdentifier
        self.points = points
        self.deviceName = deviceName
        self.title = title
    }
}

public enum HeartRateConversion {
    /// Zakres uznawany za fizjologicznie wiarygodny; wartości spoza (np. 0 = brak kontaktu) są odrzucane.
    public static let plausibleRange: ClosedRange<Double> = 25...250

    // MARK: Continuous HR

    public static func batch(
        from day: ContinuousHeartRateDay,
        polarUserID: Int,
        timeZone: TimeZone
    ) -> HeartRateBatch? {
        guard let dayStart = parseDay(day.date, timeZone: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let points: [HeartRatePoint] = day.heartRateSamples.compactMap { sample in
            let bpm = Double(sample.heartRate)
            guard plausibleRange.contains(bpm),
                  let offset = secondsSinceMidnight(sample.sampleTime) else { return nil }
            // Dodawanie przez kalendarz zachowuje poprawność w dni zmiany czasu (DST).
            let comps = DateComponents(second: offset)
            guard let date = calendar.date(byAdding: comps, to: dayStart) else { return nil }
            return HeartRatePoint(date: date, bpm: bpm)
        }
        .sorted { $0.date < $1.date }

        guard !points.isEmpty else { return nil }
        return HeartRateBatch(
            kind: .continuous,
            syncIdentifier: "polarflow.continuous-hr.\(polarUserID).\(day.date)",
            points: dedupedByDate(points),
            deviceName: nil,
            title: "Tętno całodobowe \(day.date)"
        )
    }

    // MARK: Exercise HR

    public static func batch(from exercise: PolarExercise) -> HeartRateBatch? {
        guard let start = exerciseStartDate(exercise),
              let hrSample = exercise.samples?.first(where: { $0.sampleType == PolarExercise.heartRateSampleType }),
              let rate = hrSample.recordingRate, rate > 0 else { return nil }

        let values = hrSample.data.split(separator: ",", omittingEmptySubsequences: false)
        var points: [HeartRatePoint] = []
        points.reserveCapacity(values.count)
        for (index, raw) in values.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard let bpm = Double(trimmed), plausibleRange.contains(bpm) else { continue }
            let date = start.addingTimeInterval(TimeInterval(index * rate))
            points.append(HeartRatePoint(date: date, bpm: bpm))
        }
        guard !points.isEmpty else { return nil }

        let sport = exercise.detailedSportInfo ?? exercise.sport ?? "Trening"
        return HeartRateBatch(
            kind: .exercise,
            syncIdentifier: "polarflow.exercise-hr.\(exercise.id)",
            points: points,
            deviceName: exercise.device,
            title: prettySport(sport)
        )
    }

    // MARK: Parsing helpers

    /// "2008-10-13T10:40:02" + offset w minutach -> Date (UTC).
    public static func exerciseStartDate(_ exercise: PolarExercise) -> Date? {
        let tz: TimeZone
        if let offset = exercise.startTimeUTCOffset, let t = TimeZone(secondsFromGMT: offset * 60) {
            tz = t
        } else {
            tz = .current
        }
        return parseLocalDateTime(exercise.startTime, timeZone: tz)
    }

    public static func parseLocalDateTime(_ string: String, timeZone: TimeZone) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        // Polar podaje czas z lub bez ułamków sekund.
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            f.dateFormat = format
            if let d = f.date(from: string) { return d }
        }
        return nil
    }

    public static func parseDay(_ string: String, timeZone: TimeZone) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: string)
    }

    public static func dayString(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// "HH:mm:ss" -> liczba sekund od północy.
    public static func secondsSinceMidnight(_ string: String) -> Int? {
        let parts = string.split(separator: ":").map { Int($0) }
        guard parts.count >= 2, parts.allSatisfy({ $0 != nil }) else { return nil }
        let h = parts[0]!, m = parts[1]!, s = parts.count > 2 ? parts[2]! : 0
        guard (0..<24).contains(h), (0..<60).contains(m), (0..<61).contains(s) else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// Parser czasu trwania ISO 8601 (np. "PT2H44M", "PT1H2M3.5S", "P1DT2H").
    public static func parseISODuration(_ string: String) -> TimeInterval? {
        guard string.hasPrefix("P") else { return nil }
        var total: TimeInterval = 0
        var number = ""
        var inTime = false
        var sawComponent = false
        for ch in string.dropFirst() {
            switch ch {
            case "T":
                inTime = true
            case "0"..."9", ".", ",":
                number.append(ch == "," ? "." : ch)
            default:
                guard let value = Double(number) else { return nil }
                number = ""
                sawComponent = true
                switch (ch, inTime) {
                case ("D", false): total += value * 86_400
                case ("W", false): total += value * 604_800
                case ("H", true): total += value * 3_600
                case ("M", true): total += value * 60
                case ("S", true): total += value
                default: return nil // lata/miesiące nie występują w danych Polar
                }
            }
        }
        return (number.isEmpty && sawComponent) ? total : nil
    }

    // MARK: Private

    private static func dedupedByDate(_ points: [HeartRatePoint]) -> [HeartRatePoint] {
        var result: [HeartRatePoint] = []
        result.reserveCapacity(points.count)
        for p in points where result.last?.date != p.date {
            result.append(p)
        }
        return result
    }

    private static func prettySport(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: " ").lowercased().capitalized
    }
}
