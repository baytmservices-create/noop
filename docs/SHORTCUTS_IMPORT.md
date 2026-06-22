# Shortcuts Import — Apple Health → NOOP (HealthKit-free)

The inbound twin of [Shortcuts Export](https://github.com/NoopApp/noop/wiki/Syncing-NOOP-to-Apple-Health-and-Health-Connect) (#155). A sideloaded build (free Apple ID via AltStore / SideStore) can't carry the HealthKit entitlement, so NOOP can't read Apple Health directly — it detects this as `auth == .entitlementMissing` (#348). This feature bridges the gap: a **Siri Shortcut** reads Apple Health (the Shortcuts app *does* have Health permission), writes a tiny text file, and NOOP folds it in. No entitlement, on-device, opt-in (default **OFF**).

It's wired so the data is current when you open NOOP — see [Freshness](#freshness) below.

---

## Turn it on

**NOOP → More → Data → Shortcuts Import → "Import from Shortcuts (Apple Health)".**

NOOP then reads `On My iPhone › NOOP › noop_import.txt` on every foreground (and on pull-to-refresh, and when the Shortcut hands control back), parses it, and persists the rows under the `"apple-health"` source — exactly like a manual `export.zip` import. The file is consumed after each import; upserts are idempotent by `(deviceId, day)`, so re-running is safe.

---

## The file: `noop_import.txt`

Plain text, `en_US_POSIX`, one statement per line. Your Shortcut writes it to NOOP's Documents folder (exposed via `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace`).

```
noop-import v1
# day,metric,value   — one row per metric per day; any subset; repeat days for backfill
2026-06-20,steps,8423
2026-06-20,active_kcal,512
2026-06-20,resting_hr,54
2026-06-20,hrv,48.5
2026-06-20,spo2,97
2026-06-20,resp_rate,14.5
2026-06-20,vo2max,47.2
2026-06-20,asleep_min,420
2026-06-20,deep_min,78
2026-06-20,rem_min,96
2026-06-20,core_min,210
2026-06-20,weight_kg,78.2
2026-06-20,body_fat,18.4
# optional workouts (see caveat): workout,<sport>,<startISO8601>,<endISO8601>,<kcal|->,<distanceM|->
workout,running,2026-06-20T07:00:00-07:00,2026-06-20T07:35:00-07:00,312,5200
```

Rules:
- First line `noop-import v1`, `#` comments, and blank lines are ignored.
- **Unknown metric keys are ignored** (forward-compatible), so a newer Shortcut won't break an older app.
- Missing numeric values are skipped (an empty `value` just drops that row).

### Metric keys

| Key | Apple Health source | Notes |
|---|---|---|
| `steps` | Steps | daily total |
| `active_kcal` / `basal_kcal` | Active / Resting Energy | kcal |
| `resting_hr` / `avg_hr` / `max_hr` / `walking_hr` | Heart Rate | bpm |
| `hrv` | Heart Rate Variability (SDNN) | ms |
| `spo2` | Blood Oxygen | accepts `0.97` **or** `97` → stored as % |
| `resp_rate` | Respiratory Rate | breaths/min |
| `vo2max` | VO₂ max | mL/kg·min |
| `asleep_min` / `deep_min` / `rem_min` / `core_min` / `awake_min` / `in_bed_min` | Sleep | minutes; if `asleep_min` is omitted it's **derived** as `deep + rem + core` |
| `weight_kg` / `weight_lb` | Body Mass | `_lb` is converted to kg |
| `body_fat` | Body Fat % | accepts `0.18` **or** `18` → stored as % |
| `lean_mass_kg` / `lean_mass_lb` | Lean Body Mass | `_lb` converted to kg |
| `bmi` | Body Mass Index | |

> Body composition (weight / lean mass / body fat / BMI) comes from a smart scale that writes to Apple Health — the Watch doesn't measure it. The import takes whatever is *in* Apple Health regardless of source device.

---

## Build the Shortcut

In the **Shortcuts** app → new shortcut. For each daily metric you want:

1. **Find Health Samples** → pick the type (e.g. *Steps*), set the date range (e.g. *Today* / *Yesterday*), and use **Group By → Day** so you get a per-day value. Aggregate as appropriate (*Calculate Statistics → Sum* for steps/energy, *Average* for HR/HRV/SpO₂, *Latest* for weight/VO₂max).
2. **Text** → format the line: `2026-06-20,steps,8423` (use *Format Date* `yyyy-MM-dd` for the day, then the metric key, then the value). **Add to Variable** (e.g. `Lines`).
3. After all metrics: **Combine Text** (`Lines`, separator = New Lines), and optionally prepend `noop-import v1`.
4. **Save File** → *On My iPhone › NOOP › `noop_import.txt`* → **Overwrite = On**.

Keep the window **small** (today + last night) — the upserts are idempotent by day, and a small file keeps background automations well under iOS's execution budget. For a one-time backfill of older history, use the existing **`.zip` import** (Data Sources → Apple Health) instead — it's built to stream years of data.

### Workouts caveat

Apple's Shortcuts app **cannot natively enumerate `HKWorkout`** (there's no "Workouts" type in *Find Health Samples*). To emit the optional `workout,…` lines you need a third-party Shortcuts action such as **Toolbox Pro → Get Workouts**, then format each as `workout,<sport>,<startISO>,<endISO>,<kcal>,<distanceM>` (ISO-8601 with offset, e.g. `2026-06-20T07:00:00-07:00`). Without it, daily metrics still import fine; for full workout history, the **`.zip` import** carries workouts natively.

---

## Freshness

So the data is current when you open NOOP, combine:

- **Zero-tap (automations):** in Shortcuts → **Automation**, create *When NOOP is Opened* + a time-of-day backstop (e.g. ~hourly and one ~7am for overnight sleep/HRV) + *When any Workout Ends*, all running the Shortcut with **Run Immediately on / Ask Before Running off**. NOOP reads the file on foreground (and re-polls briefly to catch a write that's still landing as you open).
- **One-tap (deterministic):** the **Sync Apple Health** button (Shortcuts Import screen) runs the Shortcut via `shortcuts://x-callback-url` and the Shortcut's final **Open URL** action returns to `noop://health-imported`, which NOOP imports on return. iOS briefly shows the Shortcuts app while it reads Health — unavoidable without the entitlement. Set the **Shortcut name** field to match your Shortcut (default `NOOP Health Sync`).

The honest ceiling on a sideload: *near-live, often zero-tap on open, with a one-tap forced sync that has a brief Shortcuts bounce, at daily-aggregate granularity, after a one-time setup.* Live per-second HR and per-workout HR/zones are not reachable through this bridge.

---

## Troubleshooting

- **Nothing imports:** confirm Shortcuts Import is **on**, and that the file exists at *On My iPhone › NOOP › `noop_import.txt`* (run the Shortcut once, check the Files app).
- **Sync button does nothing:** the **Shortcut name** in settings must match your Shortcut's name exactly; and the Shortcut's last action must be **Open URL → `noop://health-imported`** for the round-trip to return.
- **A metric stays blank:** that key wasn't in the file (or its value was empty/sparse in Health). Sleep needs an explicit `asleep_min` *or* the stage lines.
- **Weight looks wrong:** emit `weight_kg` (or `weight_lb`, which is converted) — a bare number is read as kg.
