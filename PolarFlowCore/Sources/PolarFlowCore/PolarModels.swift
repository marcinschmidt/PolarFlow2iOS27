import Foundation

// MARK: - OAuth

/// Odpowiedź z https://polarremote.com/v2/oauth2/token
public struct PolarToken: Codable, Sendable, Equatable {
    public let accessToken: String
    public let tokenType: String
    public let expiresIn: Int?
    public let userID: Int

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case userID = "x_user_id"
    }

    public init(accessToken: String, tokenType: String, expiresIn: Int?, userID: Int) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.expiresIn = expiresIn
        self.userID = userID
    }
}

// MARK: - Continuous heart rate

/// Odpowiedź z GET /v3/users/continuous-heart-rate/{date}
public struct ContinuousHeartRateDay: Codable, Sendable, Equatable {
    public struct Sample: Codable, Sendable, Equatable {
        public let heartRate: Int
        /// "HH:mm:ss", czas urządzenia (lokalny).
        public let sampleTime: String

        enum CodingKeys: String, CodingKey {
            case heartRate = "heart_rate"
            case sampleTime = "sample_time"
        }

        public init(heartRate: Int, sampleTime: String) {
            self.heartRate = heartRate
            self.sampleTime = sampleTime
        }
    }

    /// "yyyy-MM-dd"
    public let date: String
    public let heartRateSamples: [Sample]

    enum CodingKeys: String, CodingKey {
        case date
        case heartRateSamples = "heart_rate_samples"
    }

    public init(date: String, heartRateSamples: [Sample]) {
        self.date = date
        self.heartRateSamples = heartRateSamples
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        heartRateSamples = try c.decodeIfPresent([Sample].self, forKey: .heartRateSamples) ?? []
    }
}

// MARK: - Exercises

/// Element tablicy z GET /v3/exercises?samples=true
public struct PolarExercise: Codable, Sendable, Equatable, Identifiable {
    public struct HeartRateSummary: Codable, Sendable, Equatable {
        public let average: Int?
        public let maximum: Int?
    }

    public struct Sample: Codable, Sendable, Equatable {
        /// Okres próbkowania w sekundach (może być nil dla danych RR).
        public let recordingRate: Int?
        /// Kod typu próbki; "0" = tętno (Polar AccessLink, "Exercise sample types").
        public let sampleType: String
        /// Wartości rozdzielone przecinkami; puste lub "NULL" = brak sygnału czujnika.
        public let data: String

        enum CodingKeys: String, CodingKey {
            case recordingRate = "recording-rate"
            case sampleType = "sample-type"
            case data
        }

        // Dokumentacja Polar miesza nazwy z myślnikiem i podkreśleniem; akceptujemy obie.
        enum AltKeys: String, CodingKey {
            case recordingRate = "recording_rate"
            case sampleType = "sample_type"
        }

        public init(recordingRate: Int?, sampleType: String, data: String) {
            self.recordingRate = recordingRate
            self.sampleType = sampleType
            self.data = data
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let alt = try decoder.container(keyedBy: AltKeys.self)
            recordingRate = try c.decodeIfPresent(Int.self, forKey: .recordingRate)
                ?? alt.decodeIfPresent(Int.self, forKey: .recordingRate)
            // sample-type bywa stringiem ("0") lub liczbą (0), pod jedną z dwóch nazw.
            if let s = try? c.decode(String.self, forKey: .sampleType) {
                sampleType = s
            } else if let i = try? c.decode(Int.self, forKey: .sampleType) {
                sampleType = String(i)
            } else if let s = try? alt.decode(String.self, forKey: .sampleType) {
                sampleType = s
            } else {
                sampleType = try String(alt.decode(Int.self, forKey: .sampleType))
            }
            data = try c.decodeIfPresent(String.self, forKey: .data) ?? ""
        }
    }

    public let id: String
    public let device: String?
    /// Czas lokalny bez strefy, np. "2008-10-13T10:40:02".
    public let startTime: String
    /// Przesunięcie względem UTC w minutach.
    public let startTimeUTCOffset: Int?
    /// ISO 8601, np. "PT2H44M".
    public let duration: String?
    public let sport: String?
    public let detailedSportInfo: String?
    public let heartRate: HeartRateSummary?
    public let samples: [Sample]?

    enum CodingKeys: String, CodingKey {
        case id, device, duration, sport, samples
        case startTime = "start_time"
        case startTimeUTCOffset = "start_time_utc_offset"
        case detailedSportInfo = "detailed_sport_info"
        case heartRate = "heart_rate"
    }

    public init(id: String, device: String?, startTime: String, startTimeUTCOffset: Int?,
                duration: String?, sport: String?, detailedSportInfo: String?,
                heartRate: HeartRateSummary?, samples: [Sample]?) {
        self.id = id
        self.device = device
        self.startTime = startTime
        self.startTimeUTCOffset = startTimeUTCOffset
        self.duration = duration
        self.sport = sport
        self.detailedSportInfo = detailedSportInfo
        self.heartRate = heartRate
        self.samples = samples
    }

    public static let heartRateSampleType = "0"
}
