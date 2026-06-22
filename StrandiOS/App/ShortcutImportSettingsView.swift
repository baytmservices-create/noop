#if os(iOS)
import SwiftUI
import StrandDesign

/// The opt-in surface for the Apple-Health-free *import* — the inbound twin of #155's
/// `ShortcutExportSettingsView`. Sideloaded installs (free 7-day signing) can't carry the HealthKit
/// entitlement, so `HealthKitBridge` never reads Apple Health for them; this toggle instead has NOOP
/// read `Documents/noop_import.txt` on every foreground transition, and the user's Siri Shortcut
/// produces that file from Apple Health. Default OFF.
struct ShortcutImportSettingsView: View {
    @AppStorage(ShortcutHealthImport.enabledKey) private var enabled = false

    var body: some View {
        ScreenScaffold(title: "Shortcuts Import",
                       subtitle: "Apple Health into NOOP without HealthKit — for sideloaded installs.") {
            importCard
        }
    }

    private var importCard: some View {
        StrandCard(padding: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down.on.square.fill")
                        .foregroundStyle(StrandPalette.accent)
                        .accessibilityHidden(true)
                    Text("Shortcuts file import")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                }
                Toggle(isOn: $enabled) {
                    Text("Import from Shortcuts (Apple Health)")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textPrimary)
                }
                .toggleStyle(.switch)
                .tint(StrandPalette.accent)
                Text("When this is on, NOOP reads a plain-text file — On My iPhone › NOOP › noop_import.txt — each time you open the app and folds the rows into your Apple Health view: steps, heart rate, HRV, sleep, SpO₂, respiratory rate, VO₂ max, weight and body composition. Pair it with the Siri Shortcut that reads Apple Health and writes that file — no HealthKit entitlement needed, so it works on sideloaded installs. The file is consumed after each import. The setup guide and the pre-built Shortcut live in the project wiki on GitHub.")
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
