import SwiftUI

struct AdvancedConnectionSettingsView: View {
    @ObservedObject private var pool: MobileSessionConnectionPool
    @ObservedObject private var diagnostics = MobileDiagnosticsStatus.shared
    @State private var confirmsReset = false

    @MainActor
    init(pool: MobileSessionConnectionPool = .shared) {
        self.pool = pool
    }

    var body: some View {
        MobileSettingsPage("Advanced") {
            MobileSettingsSection {
                MobileSettingsNavigationRow(
                    title: "Local diagnostics",
                    detail: diagnostics.isEnabled ? "On" : "Off"
                ) {
                    MobileDiagnosticsView()
                }
            }

            MobileSettingsSection(
                "Connection reuse",
                help: MobileSettingsHelp(
                    "Threading keeps only the authenticated connection warm. Parked chats receive no terminal output, hold no viewport, and do not appear as viewers on the Mac. Set the pool size to zero to turn reuse off."
                )
            ) {
                MobileSettingsStepperRow(
                    title: "Hold connections",
                    detail: .verbatim(MobileL10n.string("%d seconds", pool.retentionSeconds)),
                    value: retentionBinding,
                    in: MobileSessionConnectionPool.minimumRetentionSeconds...MobileSessionConnectionPool.maximumRetentionSeconds,
                    step: 5
                )
                MobileSettingsDivider()
                MobileSettingsStepperRow(
                    title: "Pool size",
                    detail: pool.capacity == 0
                        ? "Off"
                        : .verbatim(MobileL10n.string("Up to %d connections", pool.capacity)),
                    value: capacityBinding,
                    in: 0...MobileSessionConnectionPool.maximumCapacity
                )
            }

            MobileSettingsSection("Live now") {
                MobileSettingsValueRow(
                    title: "Held connections",
                    value: .verbatim(MobileL10n.string("%d of %d", pool.occupancy, pool.capacity))
                )
                MobileSettingsDivider()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    MobileSettingsValueRow(
                        title: "Oldest hold",
                        value: pool.oldestHeldDuration.map { MobileSettingsText.verbatim(formatDuration($0)) }
                            ?? "None"
                    )
                }
            }

            MobileSettingsSection(
                "Since metrics reset",
                help: MobileSettingsHelp(
                    "Stored only on this iPhone. Metrics contain counts and timings, never Mac names, chat names, prompts, or a connection history."
                )
            ) {
                countRow("Reuse hit rate", formatPercent(pool.metrics.hitRate))
                MobileSettingsDivider()
                countRow("Reused", formatCount(pool.metrics.reused))
                MobileSettingsDivider()
                countRow("Pool misses", formatCount(pool.metrics.misses))
                MobileSettingsDivider()
                countRow("Connections parked", formatCount(pool.metrics.parked))
                MobileSettingsDivider()
                countRow("Held without reuse", formatCount(pool.metrics.heldWithoutReuse))
                MobileSettingsDivider()
                countRow("Peak pool size", formatCount(pool.metrics.peakOccupancy))
            }

            MobileSettingsSection("Hold timing") {
                countRow("Average before reuse", formatDuration(pool.metrics.averageReusedHold))
                MobileSettingsDivider()
                countRow("Average without reuse", formatDuration(pool.metrics.averageUnusedHold))
                MobileSettingsDivider()
                countRow(
                    "Longest hold",
                    formatDuration(Double(pool.metrics.longestHoldMilliseconds) / 1_000)
                )
            }

            MobileSettingsSection(
                "Pool outcomes",
                help: MobileSettingsHelp(
                    "Unsupported is the number of opens against older Macs that cannot park a session transport safely. They always disconnect normally."
                )
            ) {
                countRow("Expired", formatCount(pool.metrics.expiredWithoutReuse))
                MobileSettingsDivider()
                countRow("Pool was full", formatCount(pool.metrics.capacityEvictions))
                MobileSettingsDivider()
                countRow("Settings changed", formatCount(pool.metrics.configurationEvictions))
                MobileSettingsDivider()
                countRow("App backgrounded", formatCount(pool.metrics.backgroundEvictions))
                MobileSettingsDivider()
                countRow("Memory pressure", formatCount(pool.metrics.memoryPressureEvictions))
                MobileSettingsDivider()
                countRow("Switched Macs", formatCount(pool.metrics.hostChangeEvictions))
                MobileSettingsDivider()
                countRow("Connection lost while held", formatCount(pool.metrics.invalidatedWhileHeld))
                MobileSettingsDivider()
                countRow("Could not enter pool", formatCount(pool.metrics.failedToPark))
                MobileSettingsDivider()
                countRow("Mac does not support reuse", formatCount(pool.metrics.unsupported))
            }

            MobileSettingsSection(
                "Reuse by hold time",
                help: MobileSettingsHelp(
                    "Each row is reused / not reused. These fixed buckets show whether a shorter or longer hold would change the result without keeping a log."
                )
            ) {
                ageRow("Under 5 seconds", reused: \.under5Seconds)
                MobileSettingsDivider()
                ageRow("5–15 seconds", reused: \.under15Seconds)
                MobileSettingsDivider()
                ageRow("15–30 seconds", reused: \.under30Seconds)
                MobileSettingsDivider()
                ageRow("30–60 seconds", reused: \.under60Seconds)
                MobileSettingsDivider()
                ageRow("1–2 minutes", reused: \.under120Seconds)
                MobileSettingsDivider()
                ageRow("2 minutes or more", reused: \.atLeast120Seconds)
            }

            MobileSettingsSection {
                MobileSettingsRow(
                    title: "Connection metrics",
                    detail: .verbatim(MobileL10n.string(
                        "Metrics reset %@",
                        pool.metrics.resetAt.formatted(date: .abbreviated, time: .shortened)
                    ))
                ) {
                    MobileSettingsButton("Reset…") { confirmsReset = true }
                }
            }
        }
        .themedConfirmationDialog(
            "Reset connection metrics?",
            message: "Connection reuse settings stay unchanged.",
            isPresented: $confirmsReset,
            actions: [
                ThemedDialogAction("Reset Metrics", role: .destructive) {
                    pool.resetMetrics()
                },
                ThemedDialogAction("Cancel", role: .cancel),
            ]
        )
    }

    private var retentionBinding: Binding<Int> {
        Binding(
            get: { pool.retentionSeconds },
            set: { pool.setRetentionSeconds($0) }
        )
    }

    private var capacityBinding: Binding<Int> {
        Binding(
            get: { pool.capacity },
            set: { pool.setCapacity($0) }
        )
    }

    private func ageRow(
        _ title: MobileSettingsText,
        reused keyPath: KeyPath<MobileConnectionPoolAgeBuckets, Int>
    ) -> some View {
        countRow(
            title,
            MobileL10n.string(
                "%d / %d",
                pool.metrics.reusedByAge[keyPath: keyPath],
                pool.metrics.unusedByAge[keyPath: keyPath]
            )
        )
    }

    private func countRow(_ title: MobileSettingsText, _ value: String) -> some View {
        MobileSettingsValueRow(title: title, value: .verbatim(value))
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        if duration < 1 { return MobileL10n.string("Less than 1 second") }
        if duration < 1.5 { return MobileL10n.string("1 second") }
        if duration < 60 { return MobileL10n.string("%d seconds", Int(duration.rounded())) }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        if minutes == 1, seconds == 0 { return MobileL10n.string("1 minute") }
        return seconds == 0
            ? MobileL10n.string("%d minutes", minutes)
            : MobileL10n.string("%d min %d sec", minutes, seconds)
    }

    private func formatPercent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func formatCount(_ value: Int) -> String {
        value.formatted()
    }
}
