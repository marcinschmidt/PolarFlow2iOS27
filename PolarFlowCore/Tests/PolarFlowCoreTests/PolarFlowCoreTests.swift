import XCTest
@testable import PolarFlowCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ParsingTests: XCTestCase {
    func testDecodeContinuousHeartRate() throws {
        let json = """
        {"polar_user":"https://polaraccesslink.com/v3/users/627139","date":"2022-09-12",
         "heart_rate_samples":[{"heart_rate":63,"sample_time":"00:02:08"},{"heart_rate":62,"sample_time":"00:07:08"}]}
        """
        let day = try JSONDecoder().decode(ContinuousHeartRateDay.self, from: Data(json.utf8))
        XCTAssertEqual(day.date, "2022-09-12")
        XCTAssertEqual(day.heartRateSamples.count, 2)
        XCTAssertEqual(day.heartRateSamples[0].heartRate, 63)
    }

    func testDecodeExerciseWithHyphenatedSampleKeys() throws {
        let json = """
        [{"id":"2AC312F","device":"Polar Vantage V3","start_time":"2008-10-13T10:40:02",
          "start_time_utc_offset":180,"duration":"PT2H44M","sport":"RUNNING",
          "heart_rate":{"average":129,"maximum":147},
          "samples":[{"recording-rate":5,"sample-type":"0","data":"0,100,102,,97,NULL,101"},
                     {"recording-rate":5,"sample-type":"1","data":"1.2,2.3"}]}]
        """
        let ex = try JSONDecoder().decode([PolarExercise].self, from: Data(json.utf8))
        XCTAssertEqual(ex.count, 1)
        XCTAssertEqual(ex[0].samples?.first?.recordingRate, 5)
        XCTAssertEqual(ex[0].samples?.first?.sampleType, "0")
    }

    func testDecodeExerciseWithUnderscoreAndIntSampleType() throws {
        let json = """
        {"id":"X","start_time":"2024-05-01T07:00:00","samples":[{"recording_rate":1,"sample_type":0,"data":"80,81"}]}
        """
        let ex = try JSONDecoder().decode(PolarExercise.self, from: Data(json.utf8))
        XCTAssertEqual(ex.samples?.first?.sampleType, "0")
        XCTAssertEqual(ex.samples?.first?.recordingRate, 1)
    }

    func testDecodeToken() throws {
        let json = #"{"access_token":"abc","token_type":"bearer","expires_in":31535999,"x_user_id":10579}"#
        let t = try JSONDecoder().decode(PolarToken.self, from: Data(json.utf8))
        XCTAssertEqual(t.userID, 10579)
        XCTAssertEqual(t.accessToken, "abc")
    }

    func testISODuration() {
        XCTAssertEqual(HeartRateConversion.parseISODuration("PT2H44M"), 9840)
        XCTAssertEqual(HeartRateConversion.parseISODuration("PT1H2M3.5S"), 3723.5)
        XCTAssertEqual(HeartRateConversion.parseISODuration("P1DT2H"), 93600)
        XCTAssertNil(HeartRateConversion.parseISODuration("garbage"))
        XCTAssertNil(HeartRateConversion.parseISODuration("PT5"))
    }

    func testSecondsSinceMidnight() {
        XCTAssertEqual(HeartRateConversion.secondsSinceMidnight("00:02:08"), 128)
        XCTAssertEqual(HeartRateConversion.secondsSinceMidnight("23:59:59"), 86399)
        XCTAssertNil(HeartRateConversion.secondsSinceMidnight("25:00:00"))
        XCTAssertNil(HeartRateConversion.secondsSinceMidnight("ab:cd"))
    }
}

final class ConversionTests: XCTestCase {
    let warsaw = TimeZone(identifier: "Europe/Warsaw")!

    func testContinuousBatchUsesLocalTimeZone() throws {
        let day = ContinuousHeartRateDay(date: "2024-07-01", heartRateSamples: [
            .init(heartRate: 62, sampleTime: "00:07:08"),
            .init(heartRate: 63, sampleTime: "00:02:08"),
            .init(heartRate: 0, sampleTime: "00:12:08"), // brak kontaktu – odrzucony
        ])
        let batch = try XCTUnwrap(HeartRateConversion.batch(from: day, polarUserID: 42, timeZone: warsaw))
        XCTAssertEqual(batch.syncIdentifier, "polarflow.continuous-hr.42.2024-07-01")
        XCTAssertEqual(batch.points.map(\.bpm), [63, 62]) // posortowane
        // 2024-07-01 00:02:08 CEST (UTC+2) = 2024-06-30 22:02:08 UTC
        XCTAssertEqual(batch.points[0].date, Date(timeIntervalSince1970: 1_719_784_928))
    }

    func testContinuousBatchAcrossDSTChange() throws {
        // 31.03.2024 – zmiana czasu w Polsce o 02:00 -> 03:00
        let day = ContinuousHeartRateDay(date: "2024-03-31", heartRateSamples: [
            .init(heartRate: 60, sampleTime: "01:00:00"),
            .init(heartRate: 61, sampleTime: "04:00:00"),
        ])
        let batch = try XCTUnwrap(HeartRateConversion.batch(from: day, polarUserID: 1, timeZone: warsaw))
        let gap = batch.points[1].date.timeIntervalSince(batch.points[0].date)
        XCTAssertEqual(gap, 3 * 3600, accuracy: 3600) // dopuszczamy przesunięcie godzinowe w dniu DST
    }

    func testEmptyContinuousDayGivesNil() {
        let day = ContinuousHeartRateDay(date: "2024-07-01", heartRateSamples: [])
        XCTAssertNil(HeartRateConversion.batch(from: day, polarUserID: 1, timeZone: warsaw))
    }

    func testExerciseBatchSkipsNullsAndUsesRecordingRate() throws {
        let ex = PolarExercise(
            id: "2AC312F", device: "Polar Vantage V3", startTime: "2008-10-13T10:40:02",
            startTimeUTCOffset: 180, duration: "PT2H44M", sport: "RUNNING", detailedSportInfo: nil,
            heartRate: nil,
            samples: [.init(recordingRate: 5, sampleType: "0", data: "0,100,102,,97,NULL,101")]
        )
        let batch = try XCTUnwrap(HeartRateConversion.batch(from: ex))
        XCTAssertEqual(batch.points.map(\.bpm), [100, 102, 97, 101])
        // 10:40:02 UTC+3 = 07:40:02 UTC
        let start = Date(timeIntervalSince1970: 1_223_883_602)
        XCTAssertEqual(batch.points.map { $0.date.timeIntervalSince(start) }, [5, 10, 20, 30])
        XCTAssertEqual(batch.title, "Running")
        XCTAssertEqual(batch.deviceName, "Polar Vantage V3")
    }

    func testExerciseWithoutHeartRateGivesNil() {
        let ex = PolarExercise(id: "A", device: nil, startTime: "2024-01-01T10:00:00", startTimeUTCOffset: 60,
                               duration: nil, sport: nil, detailedSportInfo: nil, heartRate: nil,
                               samples: [.init(recordingRate: 1, sampleType: "1", data: "3.2")])
        XCTAssertNil(HeartRateConversion.batch(from: ex))
    }
}

final class APITests: XCTestCase {
    struct MockTransport: HTTPTransport {
        let handler: @Sendable (URLRequest) -> (Int, Data, [String: String])
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (status, data, headers) = handler(request)
            let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            return (data, resp)
        }
    }

    let creds = PolarClientCredentials(clientID: "cid", clientSecret: "secret", redirectURI: "polarflow2health://oauth")
    let token = PolarToken(accessToken: "tok", tokenType: "bearer", expiresIn: nil, userID: 7)

    func testAuthorizationURL() {
        let client = PolarAPIClient(credentials: creds, transport: MockTransport { _ in (200, Data(), [:]) })
        let url = client.authorizationURL(state: "xyz")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(url.host, "flow.polar.com")
        XCTAssertEqual(items.first { $0.name == "client_id" }?.value, "cid")
        XCTAssertEqual(items.first { $0.name == "scope" }?.value, "accesslink.read_all")
        XCTAssertEqual(items.first { $0.name == "state" }?.value, "xyz")
    }

    func testCallbackParsing() throws {
        let ok = URL(string: "polarflow2health://oauth?code=abc&state=s1")!
        XCTAssertEqual(try PolarAPIClient.authorizationCode(from: ok, expectedState: "s1"), "abc")
        XCTAssertThrowsError(try PolarAPIClient.authorizationCode(from: ok, expectedState: "other")) {
            XCTAssertEqual($0 as? PolarAPIError, .stateMismatch)
        }
        let denied = URL(string: "polarflow2health://oauth?error=access_denied&state=s1")!
        XCTAssertThrowsError(try PolarAPIClient.authorizationCode(from: denied, expectedState: "s1"))
    }

    func testTokenExchangeRequest() async throws {
        let client = PolarAPIClient(credentials: creds, transport: MockTransport { req in
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertEqual(req.url, PolarEndpoints.token)
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"),
                           "Basic " + Data("cid:secret".utf8).base64EncodedString())
            let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains("grant_type=authorization_code"))
            XCTAssertTrue(body.contains("code=c%2Fd"))
            XCTAssertTrue(body.contains("redirect_uri=polarflow2health%3A%2F%2Foauth"))
            return (200, Data(#"{"access_token":"t","token_type":"bearer","expires_in":1,"x_user_id":9}"#.utf8), [:])
        })
        let t = try await client.exchangeCode("c/d")
        XCTAssertEqual(t.userID, 9)
    }

    func testContinuous404IsNil() async throws {
        let client = PolarAPIClient(credentials: creds, transport: MockTransport { req in
            XCTAssertEqual(req.url?.path, "/v3/users/continuous-heart-rate/2024-01-01")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
            return (404, Data(), [:])
        })
        let r = try await client.continuousHeartRate(date: "2024-01-01", token: token)
        XCTAssertNil(r)
    }

    func testRateLimitAndAuthErrors() async {
        let limited = PolarAPIClient(credentials: creds, transport: MockTransport { _ in
            (429, Data(), ["RateLimit-Reset": "120, 3600"])
        })
        do {
            _ = try await limited.exercises(token: token)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? PolarAPIError, .rateLimited(retryAfter: 120))
        }
        let unauthorized = PolarAPIClient(credentials: creds, transport: MockTransport { _ in (401, Data(), [:]) })
        do {
            _ = try await unauthorized.exercises(token: token)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? PolarAPIError, .unauthorized)
        }
    }

    func testNightlyRechargeListRequest() async throws {
        let client = PolarAPIClient(credentials: creds, transport: MockTransport { req in
            XCTAssertEqual(req.url?.path, "/v3/users/nightly-recharge")
            return (200, Data(#"{"recharges":[{"date":"2024-07-02","hrv_samples":{"00:41":14}}]}"#.utf8), [:])
        })
        let list = try await client.nightlyRecharges(token: token)
        XCTAssertEqual(list.first?.hrvSamples["00:41"], 14)
    }

    func testRegisterAccepts409() async throws {
        let client = PolarAPIClient(credentials: creds, transport: MockTransport { req in
            XCTAssertEqual(req.url?.path, "/v3/users")
            return (409, Data(), [:])
        })
        try await client.registerUser(token: token)
    }
}

final class SyncEngineTests: XCTestCase {
    final class MemorySink: HealthDataSink, @unchecked Sendable {
        let lock = NSLock()
        var saved: [(HeartRateBatch, Int)] = []
        var heartbeats: [HeartbeatBatch] = []
        var hrv: [HRVBatch] = []
        func save(_ batch: HeartRateBatch, version: Int) async throws {
            lock.withLock { saved.append((batch, version)) }
        }
        func saveHeartbeats(_ batch: HeartbeatBatch, version: Int) async throws {
            lock.withLock { heartbeats.append(batch) }
        }
        func saveHRV(_ batch: HRVBatch, version: Int) async throws {
            lock.withLock { hrv.append(batch) }
        }
    }

    final class MemoryStore: SyncStateStore, @unchecked Sendable {
        let lock = NSLock()
        var state = SyncState()
        func load() -> SyncState { lock.withLock { state } }
        func save(_ s: SyncState) { lock.withLock { state = s } }
    }

    struct FakeFetcher: PolarDataFetching {
        var days: [String: ContinuousHeartRateDay]
        var exerciseList: [PolarExercise]
        var recharges: [NightlyRecharge] = []
        func continuousHeartRate(date: String, token: PolarToken) async throws -> ContinuousHeartRateDay? { days[date] }
        func exercises(token: PolarToken) async throws -> [PolarExercise] { exerciseList }
        func nightlyRecharges(token: PolarToken) async throws -> [NightlyRecharge] { recharges }
    }

    let utc = TimeZone(identifier: "UTC")!
    let token = PolarToken(accessToken: "t", tokenType: "bearer", expiresIn: nil, userID: 5)

    func options() -> SyncOptions {
        var o = SyncOptions()
        o.timeZone = utc
        return o
    }

    func testDaysToFetchInitialAndIncremental() {
        let now = Date(timeIntervalSince1970: 1_720_000_000) // 2024-07-03 09:46 UTC
        let initial = SyncEngine.daysToFetch(lastSync: nil, now: now, options: options())
        XCTAssertEqual(initial.count, 7)
        XCTAssertEqual(initial.last, "2024-07-03")
        XCTAssertEqual(initial.first, "2024-06-27")

        let sameDay = SyncEngine.daysToFetch(lastSync: now.addingTimeInterval(-3600), now: now, options: options())
        XCTAssertEqual(sameDay, ["2024-07-02", "2024-07-03"])

        let longAgo = SyncEngine.daysToFetch(lastSync: now.addingTimeInterval(-90 * 86_400), now: now, options: options())
        XCTAssertEqual(longAgo.count, 29)
    }

    func testSyncSavesAndSkipsUnchanged() async throws {
        let now = Date(timeIntervalSince1970: 1_720_000_000)
        let fetcher = FakeFetcher(
            days: ["2024-07-03": .init(date: "2024-07-03", heartRateSamples: [
                .init(heartRate: 70, sampleTime: "08:00:00"), .init(heartRate: 72, sampleTime: "08:05:00")])],
            exerciseList: [PolarExercise(id: "E1", device: "H10", startTime: "2024-07-02T18:00:00",
                                         startTimeUTCOffset: 0, duration: "PT1M", sport: "CYCLING",
                                         detailedSportInfo: nil, heartRate: nil,
                                         samples: [.init(recordingRate: 1, sampleType: "0", data: "120,121,122")])]
        )
        let sink = MemorySink()
        let store = MemoryStore()
        let engine = SyncEngine(fetcher: fetcher, sink: sink, store: store, now: { now })

        let first = try await engine.sync(token: token, options: options())
        XCTAssertEqual(first.continuousDaysSaved, 1)
        XCTAssertEqual(first.exercisesSaved, 1)
        XCTAssertEqual(first.pointsSaved, 5)
        XCTAssertEqual(sink.saved.count, 2)
        XCTAssertEqual(store.state.lastSuccessfulSync, now)

        let second = try await engine.sync(token: token, options: options())
        XCTAssertEqual(second.pointsSaved, 0)
        XCTAssertEqual(second.skippedUnchanged, 2)
        XCTAssertEqual(sink.saved.count, 2)
    }
}
