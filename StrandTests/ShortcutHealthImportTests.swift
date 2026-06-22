import XCTest
import WhoopStore
import StrandImport
@testable import Strand

/// Pins the pure parsing behind the HealthKit-free Shortcuts *import* (Documents/noop_import.txt) —
/// the inbound twin of #155. Covers the `day,metric,value` grammar, the 0–1↔0–100 normalisation for
/// SpO₂/body-fat, comment/version/blank-line skipping, forward-compatible unknown-key handling,
/// first-seen day ordering, and the optional `workout,…` line. The store-side persistence reuses
/// `AppleHealthImport.persist` (already exercised by the export-.zip importer's tests).
final class ShortcutHealthImportTests: XCTestCase {

    private func agg(_ parsed: ShortcutHealthImport.Parsed, _ day: String) -> AppleDailyAggregate? {
        parsed.daily.first { $0.day == day }
    }

    func testParsesDailyMetricsIntoAggregate() {
        let file = """
        noop-import v1
        # comment line — ignored
        2026-06-20,steps,8423
        2026-06-20,resting_hr,54
        2026-06-20,hrv,48.5
        2026-06-20,resp_rate,14.5
        2026-06-20,vo2max,47.2
        2026-06-20,active_kcal,512
        2026-06-20,asleep_min,420
        2026-06-20,deep_min,78
        2026-06-20,weight_kg,78.2
        """
        let parsed = ShortcutHealthImport.parse(file)
        XCTAssertEqual(parsed.daily.count, 1)
        let d = try! XCTUnwrap(agg(parsed, "2026-06-20"))
        XCTAssertEqual(d.steps, 8423)
        XCTAssertEqual(d.restingHr, 54)
        XCTAssertEqual(d.hrvSDNN, 48.5)
        XCTAssertEqual(d.respRate, 14.5)
        XCTAssertEqual(d.vo2max, 47.2)
        XCTAssertEqual(d.activeKcal, 512)
        XCTAssertEqual(d.asleepMin, 420)
        XCTAssertEqual(d.deepMin, 78)
        XCTAssertEqual(d.weightKg, 78.2)
        XCTAssertTrue(parsed.workouts.isEmpty)
    }

    func testNormalisesFractionalSpo2AndBodyFatToPercent() {
        let frac = ShortcutHealthImport.parse("2026-06-20,spo2,0.97\n2026-06-20,body_fat,0.184")
        XCTAssertEqual(agg(frac, "2026-06-20")?.spo2Pct, 97, accuracy: 0.001)
        XCTAssertEqual(agg(frac, "2026-06-20")?.bodyFatPct, 18.4, accuracy: 0.001)

        let pct = ShortcutHealthImport.parse("2026-06-20,spo2,97\n2026-06-20,body_fat,18.4")
        XCTAssertEqual(agg(pct, "2026-06-20")?.spo2Pct, 97, accuracy: 0.001)
        XCTAssertEqual(agg(pct, "2026-06-20")?.bodyFatPct, 18.4, accuracy: 0.001)
    }

    func testConvertsPoundsToKilograms() {
        let p = ShortcutHealthImport.parse("2026-06-20,weight_lb,170\n2026-06-20,lean_mass_lb,130")
        XCTAssertEqual(agg(p, "2026-06-20")?.weightKg ?? 0, 77.1107, accuracy: 0.01)
        XCTAssertEqual(agg(p, "2026-06-20")?.leanMassKg ?? 0, 58.9670, accuracy: 0.01)

        // kg lines stay as-is.
        let k = ShortcutHealthImport.parse("2026-06-20,weight_kg,78.2")
        XCTAssertEqual(agg(k, "2026-06-20")?.weightKg, 78.2)
    }

    func testDerivesAsleepFromStagesWhenAbsentButExplicitWins() {
        // No asleep_min line → derive deep + rem + core.
        let derived = ShortcutHealthImport.parse("""
        2026-06-20,deep_min,80
        2026-06-20,rem_min,90
        2026-06-20,core_min,200
        """)
        XCTAssertEqual(agg(derived, "2026-06-20")?.asleepMin, 370)

        // Explicit asleep_min is authoritative, not overwritten by the derivation.
        let explicit = ShortcutHealthImport.parse("""
        2026-06-20,asleep_min,400
        2026-06-20,deep_min,80
        2026-06-20,rem_min,90
        2026-06-20,core_min,200
        """)
        XCTAssertEqual(agg(explicit, "2026-06-20")?.asleepMin, 400)

        // No sleep data at all → nil (not 0).
        XCTAssertNil(agg(ShortcutHealthImport.parse("2026-06-20,steps,100"), "2026-06-20")?.asleepMin)
    }

    func testIgnoresUnknownKeysBlankAndMalformedLines() throws {
        let file = """

        2026-06-20,steps,8000
        2026-06-20,future_metric,123
        garbage-without-enough-fields
        2026-06-20,hrv,notanumber
        """
        let parsed = ShortcutHealthImport.parse(file)
        let d = try XCTUnwrap(agg(parsed, "2026-06-20"))
        XCTAssertEqual(d.steps, 8000)           // valid row kept
        XCTAssertNil(d.hrvSDNN)                  // non-numeric value skipped, not crashed
        // An unknown key ("future_metric") is silently ignored — forward-compatible — and never
        // creates a stray field on the aggregate. Only the one real day is produced.
        XCTAssertEqual(parsed.daily.count, 1)
    }

    func testPreservesFirstSeenDayOrderForBackfill() {
        let file = """
        2026-06-18,steps,1
        2026-06-20,steps,3
        2026-06-19,steps,2
        2026-06-20,hrv,40
        """
        let parsed = ShortcutHealthImport.parse(file)
        XCTAssertEqual(parsed.daily.map(\.day), ["2026-06-18", "2026-06-20", "2026-06-19"])
        XCTAssertEqual(agg(parsed, "2026-06-20")?.steps, 3)
        XCTAssertEqual(agg(parsed, "2026-06-20")?.hrvSDNN, 40)
    }

    func testParsesWorkoutLine() {
        let file = "workout,running,2026-06-20T07:00:00-07:00,2026-06-20T07:35:00-07:00,312,5200"
        let parsed = ShortcutHealthImport.parse(file)
        XCTAssertEqual(parsed.workouts.count, 1)
        let w = parsed.workouts[0]
        XCTAssertEqual(w.sport, "running")
        XCTAssertEqual(w.source, WorkoutSource.appleHealthSource)
        XCTAssertEqual(w.energyKcal, 312)
        XCTAssertEqual(w.distanceM, 5200)
        XCTAssertEqual(w.durationS, 35 * 60)        // 35 minutes
        XCTAssertGreaterThan(w.endTs, w.startTs)
    }

    func testRejectsWorkoutWithBadDates() {
        XCTAssertTrue(ShortcutHealthImport.parse("workout,running,nope,nope").workouts.isEmpty)
        // end before start → rejected
        XCTAssertTrue(ShortcutHealthImport.parse(
            "workout,run,2026-06-20T08:00:00-07:00,2026-06-20T07:00:00-07:00,,").workouts.isEmpty)
    }
}
