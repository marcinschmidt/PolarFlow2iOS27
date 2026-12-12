import XCTest
@testable import PolarFlowCore

final class RRConversionTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    let warsaw = TimeZone(identifier: "Europe/Warsaw")!

    /// 2024-07-02T18:00:00Z
    let start = Date(timeIntervalSince1970: 1_719_943_200)

    func exercise(rr: String, sampleType: String = "11", recordingRate: Int? = nil) -> PolarExercise {
        PolarExercise(id: "E1", device: "Polar H10", startTime: "2024-07-02T18:00:00", startTimeUTCOffset: 0,
                      duration: "PT20M", sport: "RUNNING", detailedSportInfo: nil, heartRate: nil,
                      samples: [.init(recordingRate: 1, sampleType: "0", data: "120,121"),
                                .init(recordingRate: recordingRate, sampleType: sampleType, data: rr)])
    }

    func testRRSampleDetectedByNullRecordingRateEvenWithUnknownCode() {
        let ex = exercise(rr: "800,810", sampleType: "99", recordingRate: nil)
        XCTAssertEqual(RRConversion.rrSample(in: ex)?.data, "800,810")
    }

    func testTimelineSumsIntervalsAndStopsAtSignalLoss() {
        let (entries, dropped) = RRConversion.timeline(fromRRData: "1000,500,3000,NULL,800,900")
        XCTAssertEqual(entries.map(\.time), [1.0, 1.5, 4.5])
        XCTAssertEqual(entries.map(\.plausible), [true, true, false])
        XCTAssertEqual(dropped, 2)
    }

    func testHeartbeatSeriesWindowsGapsAndOffsets() throws {
        // 400 × 1000 ms = 400 s -> okna 0–300 s i 300–400 s; jeden artefakt (100 ms) w środku
        var values = Array(repeating: "1000", count: 400)
        values[10] = "100"
        let batch = try XCTUnwrap(RRConversion.heartbeatBatch(from: exercise(rr: values.joined(separator: ","))))
        XCTAssertEqual(batch.series.count, 2)
        XCTAssertEqual(batch.beatCount, 399)
        XCTAssertEqual(batch.groupKey, "polarflow.exercise-rr.E1")
        let first = batch.series[0]
        XCTAssertEqual(first.startDate, start)
        XCTAssertEqual(first.beats.first?.offset, 1.0)
        XCTAssertFalse(first.beats[0].precededByGap)
        // uderzenie po artefakcie oznaczone jako poprzedzone przerwą
        XCTAssertTrue(first.beats[10].precededByGap)
        XCTAssertEqual(first.beats.filter(\.precededByGap).count, 1)
        let second = batch.series[1]
        XCTAssertEqual(second.startDate, start.addingTimeInterval(300))
        XCTAssertEqual(second.syncIdentifier, "polarflow.exercise-rr.E1.1.0")
        XCTAssertTrue(second.beats.allSatisfy { $0.offset > 0 && $0.offset <= 300 })
    }

    func testHeartbeatSeriesRespectsMaxBeats() throws {
        let values = Array(repeating: "500", count: 500).joined(separator: ",") // 250 s, jedno okno
        let batch = try XCTUnwrap(RRConversion.heartbeatBatch(from: exercise(rr: values), maxBeatsPerSeries: 200))
        XCTAssertEqual(batch.series.map(\.beats.count), [200, 200, 100])
        XCTAssertEqual(batch.beatCount, 500)
        XCTAssertEqual(Set(batch.series.map(\.syncIdentifier)).count, 3)
        // offset pierwszego uderzenia każdej kolejnej części = 0 (seria zaczyna się w chwili uderzenia)
        XCTAssertEqual(batch.series[1].beats.first?.offset, 0)
        XCTAssertEqual(batch.series[1].startDate, start.addingTimeInterval(100.5))
    }

    func testSDNNAndRMSSDKnownValues() {
        XCTAssertEqual(RRConversion.sdnn([800, 820, 780, 800])!, 16.3299, accuracy: 0.001)
        // różnice: 20, -40, 20 -> sqrt((400+1600+400)/3)
        XCTAssertEqual(RRConversion.rmssd([800, 820, 780, 800])!, 28.2843, accuracy: 0.001)
        XCTAssertNil(RRConversion.sdnn([800]))
    }

    func testSDNNWindowsCoverageAndFiltering() throws {
        // okno 0: 375 × (800/840 naprzemiennie) = 307,5 s -> pełne; okno 1: tylko 7,5 s -> pominięte
        let values = (0..<375).map { $0 % 2 == 0 ? "800" : "840" }
        var withEctopic = values
        withEctopic[100] = "1300" // > 20% skok: usunięty z NN, ale czas płynie dalej
        let batch = try XCTUnwrap(RRConversion.sdnnBatch(from: exercise(rr: withEctopic.joined(separator: ","))))
        XCTAssertEqual(batch.samples.count, 1)
        let s = batch.samples[0]
        XCTAssertEqual(s.metric, .sdnn)
        XCTAssertEqual(s.context, .exercise)
        XCTAssertEqual(s.startDate, start)
        XCTAssertEqual(s.endDate, start.addingTimeInterval(300))
        XCTAssertEqual(s.milliseconds, 20, accuracy: 0.2)
        XCTAssertEqual(try XCTUnwrap(s.rmssdMilliseconds), 40, accuracy: 0.001)
        XCTAssertLessThan(try XCTUnwrap(s.nnCount), 375)
    }

    func testNightlyRechargeRMSSDTimesAcrossMidnight() throws {
        let json = """
        {"recharges":[{"polar_user":"https://www.polaraccesslink/v3/users/1","date":"2024-07-02",
          "heart_rate_avg":55,"beat_to_beat_avg":1090,"heart_rate_variability_avg":42,
          "breathing_rate_avg":14.1,"nightly_recharge_status":4,"ans_charge":1.5,"ans_charge_status":3,
          "hrv_samples":{"23:51":38,"00:41":44,"00:46":41},
          "breathing_samples":{"00:39":13.4}}]}
        """
        let list = try JSONDecoder().decode(NightlyRechargeList.self, from: Data(json.utf8))
        XCTAssertEqual(list.recharges.first?.heartRateVariabilityAvg, 42)
        let batch = try XCTUnwrap(RRConversion.rmssdBatch(from: list.recharges[0], polarUserID: 1, timeZone: warsaw))
        XCTAssertEqual(batch.samples.map(\.milliseconds), [38, 44, 41])
        XCTAssertTrue(batch.samples.allSatisfy { $0.metric == .rmssd && $0.context == .sleep })
        // 23:51 CEST 1 lipca = 21:51 UTC
        XCTAssertEqual(batch.samples[0].startDate, Date(timeIntervalSince1970: 1_719_870_660))
        XCTAssertEqual(batch.samples[0].endDate.timeIntervalSince(batch.samples[0].startDate), 300)
        XCTAssertEqual(batch.samples[1].syncIdentifier, "polarflow.recharge-rmssd.1.2024-07-02.0041")
        XCTAssertEqual(batch.groupKey, "polarflow.recharge-hrv.1.2024-07-02")
    }
}

final class HRVSyncTests: XCTestCase {
    func testSyncWritesRRSDNNAndOptionalRMSSD() async throws {
        let now = Date(timeIntervalSince1970: 1_720_000_000)
        let rr = Array(repeating: "1000", count: 310).joined(separator: ",")
        let ex = PolarExercise(id: "E9", device: "H10", startTime: "2024-07-02T18:00:00", startTimeUTCOffset: 0,
                               duration: "PT6M", sport: "RUNNING", detailedSportInfo: nil, heartRate: nil,
                               samples: [.init(recordingRate: nil, sampleType: "11", data: rr)])
        var fetcher = SyncEngineTests.FakeFetcher(days: [:], exerciseList: [ex])
        fetcher.recharges = [NightlyRecharge(date: "2024-07-03", hrvSamples: ["01:00": 40, "01:05": 42])]
        let sink = SyncEngineTests.MemorySink()
        let store = SyncEngineTests.MemoryStore()
        let engine = SyncEngine(fetcher: fetcher, sink: sink, store: store, now: { now })

        var options = SyncOptions()
        options.timeZone = TimeZone(identifier: "UTC")!
        options.includeContinuous = false
        let token = PolarToken(accessToken: "t", tokenType: "bearer", expiresIn: nil, userID: 5)

        // domyślnie RMSSD wyłączone
        let r1 = try await engine.sync(token: token, options: options)
        XCTAssertEqual(r1.rrBeatsSaved, 310)
        XCTAssertEqual(r1.hrvSamplesSaved, 1) // jedno pełne okno SDNN
        XCTAssertEqual(sink.hrv.count, 1)
        XCTAssertTrue(r1.warnings.contains { $0.contains("nie zawiera próbek tętna") })

        options.includeNightlyRMSSD = true
        let r2 = try await engine.sync(token: token, options: options)
        XCTAssertEqual(r2.rrBeatsSaved, 0) // niezmienione
        XCTAssertEqual(r2.hrvSamplesSaved, 2)
        XCTAssertEqual(sink.hrv.last?.samples.first?.metric, .rmssd)
        XCTAssertTrue(r2.summary.contains("HRV: 2"))
    }
}
