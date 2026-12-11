import AgentSweepCore
import SwiftUI

/// The menu-bar window. Built from stacks (no List) so it can also be rendered to an image.
struct MenuContentView: View {
    @ObservedObject var model: AppModel
    var openCleanup: () -> Void = {}
    var quit: () -> Void = {}
    @State private var showIgnored = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.octagon").foregroundStyle(.red).font(.caption)
            }
            if !model.recentAlerts.isEmpty { alertsSection }
            if !model.ignored.isEmpty { ignoredSection }
            if let scan = model.scan {
                toolsSection(scan)
                topItemsSection(scan)
            } else if model.isScanning {
                Text("Scanning…").foregroundStyle(.secondary)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AgentSweep").font(.headline)
                if let scan = model.scan {
                    Text("\(Format.bytes(scan.totalBytes)) of agent residue · scanned \(scan.date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.isScanning {
                ProgressView().controlSize(.small)
            } else {
                Button("Scan now") { Task { await model.scanNow() } }
            }
        }
    }

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Fast growth", systemImage: "exclamationmark.triangle.fill", color: .orange)
            ForEach(model.recentAlerts.prefix(3)) { a in
                VStack(alignment: .leading, spacing: 2) {
                    Text(display(a.path)).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text("\(Format.signed(a.grownBytes)) · \(Format.bytes(Int64(a.bytesPerDay)))/day · \(a.detectedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Button("Show in Finder") { model.revealInFinder(a.path) }
                        Button("Ignore this path") { model.ignore(a.path) }
                            .help("Stop alerting about this path. The file itself is not touched.")
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    /// "Ignored (n)" with a way to undo each ignore. Shown even when no alert is left.
    private var ignoredSection: some View {
        DisclosureGroup(isExpanded: $showIgnored) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.ignored, id: \.self) { p in
                    HStack {
                        Text(display(p)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Stop ignoring") { model.stopIgnoring(p) }.buttonStyle(.link)
                    }
                }
            }
            .padding(.top, 2)
        } label: {
            Text("Ignored (\(model.ignored.count))").foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func toolsSection(_ scan: ScanResult) -> some View {
        let tools = Array(scan.tools.prefix(10))
        let largest = max(tools.map(\.bytes).max() ?? 1, 1)
        let total = max(scan.totalBytes, 1)
        return VStack(alignment: .leading, spacing: 5) {
            sectionTitle("By tool", systemImage: "square.stack.3d.up", color: .secondary)
            ForEach(tools, id: \.tool) { t in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(t.tool)
                        Spacer()
                        weekly(model.growth[t.tool]).frame(width: 104, alignment: .trailing)
                        Text(Format.bytes(t.bytes)).monospacedDigit().frame(width: 70, alignment: .trailing)
                    }
                    .font(.callout)
                    shareBar(t.bytes, largest: largest)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue("\(Int((Double(t.bytes) / Double(total) * 100).rounded())) percent of the total")
            }
        }
    }

    /// Bar length is relative to the largest tool, so smaller tools stay readable; any
    /// non-empty tool gets at least a sliver.
    private func shareBar(_ bytes: Int64, largest: Int64) -> some View {
        let width = Self.barWidth
        let fill = bytes > 0 ? max(3, width * CGFloat(Double(bytes) / Double(largest))) : 0
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.secondary.opacity(0.18)).frame(width: width)
            Capsule().fill(Color.accentColor.opacity(0.75)).frame(width: fill)
        }
        .frame(width: width, height: 3)
        .accessibilityHidden(true)
    }

    /// Inner width of the menu (380 minus 2 × 14 padding).
    private static let barWidth: CGFloat = 352

    @ViewBuilder
    private func weekly(_ g: ToolGrowth?) -> some View {
        if let d = g?.weekDelta, d != 0, let days = g?.weekPeriodDays {
            // Label with the real period until a week of history exists.
            let period = days >= 6.5 ? "wk" : days >= 1 ? String(format: "%.0fd", days) : String(format: "%.0fh", max(1, days * 24))
            // The arrow carries the direction; colour only repeats it.
            HStack(spacing: 2) {
                Image(systemName: d > 0 ? "arrow.up" : "arrow.down").imageScale(.small)
                    .foregroundStyle(d > 0 ? Color.red : Color.green)
                Text("\(Format.signed(d))/\(period)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityLabel("\(d > 0 ? "grew" : "shrank") \(Format.bytes(abs(d))) in \(period)")
        } else {
            Text("–").font(.caption).foregroundStyle(.tertiary).accessibilityLabel("no growth data yet")
        }
    }

    private func topItemsSection(_ scan: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Largest items", systemImage: "arrow.up.right.square", color: .secondary)
            ForEach(scan.topItems(5), id: \.path) { item in
                HStack {
                    Text(display(item.path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Format.bytes(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                openCleanup()
            } label: {
                Label("Review cleanup (\(model.plan.items.count))", systemImage: "trash")
            }
            .disabled(model.plan.items.isEmpty)
            Spacer()
            Button("Quit", action: quit)
        }
    }

    private func sectionTitle(_ s: String, systemImage: String, color: Color) -> some View {
        Label(s, systemImage: systemImage).font(.caption.weight(.semibold)).foregroundStyle(color)
    }

    private func display(_ p: String) -> String { model.home?.display(p) ?? p }
}
