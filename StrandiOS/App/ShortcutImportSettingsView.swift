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
    @AppStorage(ShortcutHealthImport.shortcutNameKey) private var shortcutName = ShortcutHealthImport.defaultShortcutName

    var body: some View {
        ScreenScaffold(title: "Shortcuts Import",
                       subtitle: "Apple Health into NOOP without HealthKit — for sideloaded installs.") {
            VStack(alignment: .leading, spacing: 16) {
                importCard
                syncCard
            }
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
                Text("For hands-off freshness, set a Personal Automation (Shortcuts app → Automation) to run that Shortcut “When NOOP is Opened” and on a schedule, with Run Immediately on.")
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The deterministic "make it current now" affordance: runs the user's sync Shortcut via
    /// x-callback-url so it reads Apple Health, writes the drop file, and hands control back to NOOP,
    /// which imports on return (StrandiOSApp.onOpenURL). iOS briefly foregrounds the Shortcuts app.
    private var syncCard: some View {
        StrandCard(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(StrandPalette.accent)
                        .accessibilityHidden(true)
                    Text("Sync now")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                }
                Text("Runs your Apple Health Shortcut and returns to NOOP with the latest data. iOS briefly shows the Shortcuts app while it reads Health.")
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Shortcut name")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                    TextField(ShortcutHealthImport.defaultShortcutName, text: $shortcutName)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }
                Button {
                    ShortcutHealthImport.runSyncShortcut()
                } label: {
                    Label("Sync Apple Health", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .tint(StrandPalette.accent)
                .disabled(!enabled)
            }
        }
    }
}
#endif
