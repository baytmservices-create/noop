import Foundation
import WhoopStore
import StrandImport

/// Apple-Health-free *import* for sideloaded iOS installs — the inbound twin of `ShortcutHealthExport`
/// (#155). A free (7-day) signing identity can't carry the HealthKit entitlement, so `HealthKitBridge`
/// never reads Apple Health for sideloaders. Instead, the user's Siri Shortcut reads their Apple Watch
/// metrics out of Apple Health (the Shortcuts app HAS Health permission) and writes a small plain-text
/// file the app picks up:
///
///     On My iPhone › NOOP › noop_import.txt   (Documents, already exposed via UIFileSharingEnabled — #155)
///
/// NOOP reads it on foreground (`StrandiOSApp` scenePhase `.active`), folds it into `AppleDailyAggregate`s,
/// and persists them under the `"apple-health"` source via the SAME pipeline the export-`.zip` importer
/// uses (`AppleHealthImport.persist`) — so the data appears in `AppleHealthView` exactly like a manual
/// `.zip` import. The file is consumed (deleted) after a successful import so the same rows aren't
/// re-applied; the underlying upserts are keyed by `(deviceId, day)` so re-imports are idempotent anyway.
///
/// Mirrors `ShortcutHealthExport`'s shape: a platform-neutral enum in `Strand/Data/` (no UIKit) with a
/// pure, unit-testable `parse`; the iOS-only scenePhase trigger lives in `StrandiOSApp` and the opt-in
/// toggle in `StrandiOS/App/ShortcutImportSettingsView`.
///
/// Tagging the rows `"apple-health"` is also what keeps this loop-free with #155: `ShortcutHealthExport`
/// reads ONLY the strap source (`repo.deviceId`), never `"apple-health"`, so an imported value can never
/// round-trip back out through the export drop file.
enum ShortcutHealthImport {

    /// Opt-in gate (default OFF — every automation in NOOP is optional). Mirrors the export's key.
    static let enabledKey = "noop.shortcutImport.enabled"
    static let fileName = "noop_import.txt"
    /// Current file schema tag. The grammar can evolve; an unknown leading tag is ignored, not mis-parsed.
    static let formatVersion = "noop-import v1"

    /// Name of the user's Apple-Health sync Shortcut, launched by the "Sync now" affordance. Editable
    /// in settings so a renamed Shortcut still works; defaults to the name the wiki ships.
    static let shortcutNameKey = "noop.shortcutImport.shortcutName"
    static let defaultShortcutName = "NOOP Health Sync"
    /// The x-callback hosts the sync Shortcut opens when it finishes. NOOP's onOpenURL handler matches
    /// ONLY these and turns success into an import — never re-launching the Shortcut (would ping-pong).
    static let callbackSuccessHost = "health-imported"
    static let callbackErrorHost = "health-error"

    enum Outcome: Equatable {
        case imported(days: Int, workouts: Int)
        case nothingToImport
        case failure(String)
    }

    /// One parsed file: per-day aggregates + any workout rows. Pure result of `parse`.
    struct Parsed: Equatable {
        var daily: [AppleDailyAggregate]
        var workouts: [WorkoutRow]
    }

    // MARK: - Entry point (iOS scenePhase .active hook in StrandiOSApp)

    /// Foreground hook. No-op until the user opts in. Reads `Documents/noop_import.txt`, persists it
    /// under `"apple-health"`, consumes the file, and refreshes the UI.
    /// Reentrancy guard. The x-callback return fires BOTH onOpenURL and scenePhase `.active`, and
    /// pull-to-refresh can overlap too. `@MainActor` makes this flag's check-and-set non-interleaving up
    /// to the first `await`, so overlapping triggers collapse to a single import instead of racing.
    @MainActor private static var isImporting = false

    @MainActor
    @discardableResult
    static func importIfEnabled(repo: Repository) async -> Outcome {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return .nothingToImport }
        guard !isImporting else { return .nothingToImport }
        isImporting = true
        defer { isImporting = false }

        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return .failure("No Documents directory.")
        }
        let url = docs.appendingPathComponent(fileName)

        // Atomically CLAIM the drop file before parsing: re-poll for it (tolerating a "When NOOP is
        // Opened" automation that's still writing), then MOVE it aside to a private path. The move both
        // (a) tolerates that open-automation race and (b) guarantees we never delete a FRESHER file the
        // Shortcut writes while we're persisting — that new noop_import.txt stays at the original path
        // for the next import instead of being clobbered by our delete.
        guard let claimed = await claimDropFile(at: url, docs: docs) else { return .nothingToImport }
        defer { try? FileManager.default.removeItem(at: claimed) }   // consume only the claimed copy

        guard let text = try? String(contentsOf: claimed, encoding: .utf8), !text.isEmpty else {
            return .nothingToImport
        }
        guard let store = await repo.storeHandle() else {
            return .failure("Couldn't open the local store.")
        }

        let parsed = parse(text)
        guard !parsed.daily.isEmpty || !parsed.workouts.isEmpty else { return .nothingToImport }

        do {
            try await AppleHealthImport.persist(daily: parsed.daily, workouts: parsed.workouts,
                                                into: store, deviceId: Repository.appleHealthSource)
            await repo.refresh()
            return .imported(days: parsed.daily.count, workouts: parsed.workouts.count)
        } catch {
            return .failure("Shortcut import failed: \(error.localizedDescription)")
        }
    }

    /// Re-poll for the drop file (tolerating a concurrent Shortcut write), then atomically move it to a
    /// private path and return that URL — claiming it so a fresher write isn't lost and overlapping
    /// callers don't double-process. Up to `attempts` tries ~500 ms apart; nil if no file appears. When
    /// a file is already present the first pass claims it immediately, so the common case never waits.
    @MainActor
    private static func claimDropFile(at url: URL, docs: URL, attempts: Int = 3) async -> URL? {
        let fm = FileManager.default
        let claimed = docs.appendingPathComponent("noop_import.processing.txt")
        for i in 0..<attempts {
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: claimed)                 // clear any stale claim from a prior crash
                return (try? fm.moveItem(at: url, to: claimed)) != nil ? claimed : nil
            }
            if i < attempts - 1 { try? await Task.sleep(nanoseconds: 500_000_000) }
        }
        return nil
    }

    // MARK: - On-demand sync (deterministic "make it current now")

    /// Launch the user's Apple-Health sync Shortcut and ask it to hand control back to NOOP when done.
    /// The Shortcut (installed once from the wiki) reads Apple Health, writes `noop_import.txt`, and its
    /// final action opens the x-success URL — which NOOP's onOpenURL handler turns into an import (see
    /// `callbackSuccessHost`). This is the one-tap "make it current now" path. iOS forces a brief
    /// Shortcuts-app foreground for the read; there is no entitlement-free way around that. Degrades
    /// gracefully: if the callback is ever dropped, the next foreground's scenePhase import still folds
    /// in whatever the Shortcut wrote.
    @MainActor
    static func runSyncShortcut() {
        let name = (UserDefaults.standard.string(forKey: shortcutNameKey) ?? defaultShortcutName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // Assemble via URLComponents so the name and callback values are correctly percent-encoded
        // (robust if the Shortcut name or a callback host ever contains reserved characters).
        var c = URLComponents()
        c.scheme = "shortcuts"
        c.host = "x-callback-url"
        c.path = "/run-shortcut"
        c.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "x-success", value: "noop://\(callbackSuccessHost)"),
            URLQueryItem(name: "x-error", value: "noop://\(callbackErrorHost)"),
        ]
        if let url = c.url { PlatformOpen.url(url) }
    }

    // MARK: - Pure parsing (unit-testable; no FileManager, no store)

    /// Parse the file body. Grammar (en_US_POSIX, one statement per line):
    ///   - line 1 (optional): `noop-import v1`
    ///   - `#…` and blank lines: ignored
    ///   - daily metric:  `yyyy-MM-dd,<metric>,<value>`
    ///   - workout:       `workout,<sport>,<startISO8601>,<endISO8601>,<kcal|->,<distanceM|->`
    ///
    /// Unknown metric keys are ignored (forward-compatible). Non-numeric / `-` values are skipped.
    /// `spo2` and `body_fat` accept either HealthKit's native 0–1 fraction or a 0–100 percentage and
    /// normalise to percent. Day order is preserved (first-seen) so a backfill file stays stable.
    static func parse(_ text: String) -> Parsed {
        var builders: [String: DayBuilder] = [:]
        var order: [String] = []
        var workouts: [WorkoutRow] = []

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("noop-import") { continue }

            let f = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }

            if f.first == "workout" {
                if let w = parseWorkout(f) { workouts.append(w) }
                continue
            }

            guard f.count >= 3, isDay(f[0]), let value = Double(f[2]) else { continue }
            let day = f[0]
            if builders[day] == nil { builders[day] = DayBuilder(); order.append(day) }
            builders[day]?.apply(metric: f[1], value: value)
        }

        let daily = order.compactMap { builders[$0]?.build(day: $0) }
        return Parsed(daily: daily, workouts: workouts)
    }

    // MARK: - Internals

    /// Mutable per-day accumulator → immutable `AppleDailyAggregate`.
    private struct DayBuilder {
        var restingHr, hrvSDNN, spo2Pct, respRate: Double?
        var avgHr, maxHr, walkingHr: Double?
        var steps, activeKcal, basalKcal, vo2max: Double?
        var weightKg, bodyFatPct, leanMassKg, bmi: Double?
        var asleepMin, deepMin, remMin, coreMin, awakeMin, inBedMin: Double?

        mutating func apply(metric: String, value v: Double) {
            switch metric {
            case "resting_hr":   restingHr = v
            case "hrv":          hrvSDNN = v
            case "spo2":         spo2Pct = v <= 1.0 ? v * 100 : v
            case "resp_rate":    respRate = v
            case "avg_hr":       avgHr = v
            case "max_hr":       maxHr = v
            case "walking_hr":   walkingHr = v
            case "steps":        steps = v
            case "active_kcal":  activeKcal = v
            case "basal_kcal":   basalKcal = v
            case "vo2max":       vo2max = v
            case "weight_kg":    weightKg = v
            case "weight_lb":    weightKg = v * 0.45359237   // Health may store mass in lb; NOOP stores kg
            case "body_fat":     bodyFatPct = v <= 1.0 ? v * 100 : v
            case "lean_mass_kg": leanMassKg = v
            case "lean_mass_lb": leanMassKg = v * 0.45359237
            case "bmi":          bmi = v
            case "asleep_min":   asleepMin = v
            case "deep_min":     deepMin = v
            case "rem_min":      remMin = v
            case "core_min":     coreMin = v
            case "awake_min":    awakeMin = v
            case "in_bed_min":   inBedMin = v
            default: break   // forward-compatible: ignore unknown keys
            }
        }

        func build(day: String) -> AppleDailyAggregate {
            // If the Shortcut emitted sleep STAGES but no explicit asleep_min, derive the total so the
            // Sleep chart isn't blank: time asleep = deep + REM + core (awake / in-bed excluded).
            let asleep = asleepMin ?? {
                let stages = [deepMin, remMin, coreMin].compactMap { $0 }
                return stages.isEmpty ? nil : stages.reduce(0, +)
            }()
            return AppleDailyAggregate(
                day: day,
                restingHr: restingHr, hrvSDNN: hrvSDNN, spo2Pct: spo2Pct, respRate: respRate,
                avgHr: avgHr, maxHr: maxHr, walkingHr: walkingHr,
                steps: steps, activeKcal: activeKcal, basalKcal: basalKcal, vo2max: vo2max,
                weightKg: weightKg, bodyFatPct: bodyFatPct, leanMassKg: leanMassKg, bmi: bmi,
                asleepMin: asleep, deepMin: deepMin, remMin: remMin, coreMin: coreMin,
                awakeMin: awakeMin, inBedMin: inBedMin)
        }
    }

    /// `workout,<sport>,<startISO>,<endISO>,<kcal|->,<distanceM|->` → an Apple-sourced `WorkoutRow`.
    private static func parseWorkout(_ f: [String]) -> WorkoutRow? {
        guard f.count >= 4,
              let start = isoDate(f[2]), let end = isoDate(f[3]), end >= start else { return nil }
        let startTs = Int(start.timeIntervalSince1970)
        let endTs = Int(end.timeIntervalSince1970)
        let sport = f[1].isEmpty ? "workout" : f[1]
        let kcal = f.count > 4 ? Double(f[4]) : nil
        let dist = f.count > 5 ? Double(f[5]) : nil
        return WorkoutRow(startTs: startTs, endTs: endTs, sport: sport,
                          source: WorkoutSource.appleHealthSource,
                          durationS: Double(endTs - startTs), energyKcal: kcal,
                          avgHr: nil, maxHr: nil, strain: nil,
                          distanceM: dist, zonesJSON: nil, notes: nil)
    }

    /// `yyyy-MM-dd`: exactly 10 chars, hyphen at index 4, digits-and-hyphens only. The store keys
    /// days by this exact string (per the project's `en_US_POSIX` date contract).
    private static func isDay(_ s: String) -> Bool {
        s.count == 10
            && s[s.index(s.startIndex, offsetBy: 4)] == "-"
            && s.allSatisfy { $0.isNumber || $0 == "-" }
    }

    /// ISO-8601 with offset (e.g. `2026-06-20T07:00:00-07:00`). Single shared instance — `parse` is
    /// synchronous and only ever used from one task at a time (mirrors `ShortcutHealthExport`).
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static func isoDate(_ s: String) -> Date? { iso.date(from: s) }
}
