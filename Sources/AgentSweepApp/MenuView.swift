import AgentSweepCore
import SwiftUI

/// The menu-bar window. Built from stacks (no List) so it can also be rendered to an image.
struct MenuContentView: View {
    @ObservedObject var model: AppModel
    var openCleanup: () -> Void = {}
    var quit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.octagon").foregroundStyle(.red).font(.caption)
            }
            if !model.recentAlerts.isEmpty { alertsSection }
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
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Fast growth", systemImage: "exclamationmark.triangle.fill", color: .orange)
            ForEach(model.recentAlerts.prefix(3)) { a in
                VStack(alignment: .leading, spacing: 1) {
                    Text(display(a.path)).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text("\(Format.signed(a.grownBytes)) · \(Format.bytes(Int64(a.bytesPerDay)))/day · \(a.detectedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private func toolsSection(_ scan: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("By tool", systemImage: "square.stack.3d.up", color: .secondary)
            ForEach(scan.tools.prefix(10), id: \.tool) { t in
                HStack {
                    Text(t.tool)
                    Spacer()
                    weekly(model.growth[t.tool])
                    Text(Format.bytes(t.bytes)).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
                }
                .font(.callout)
            }
        }
    }

    @ViewBuilder
    private func weekly(_ g: ToolGrowth?) -> some View {
        if let d = g?.weekDelta, d != 0, let days = g?.weekPeriodDays {
            // Label with the real period until a week of history exists.
            let period = days >= 6.5 ? "wk" : days >= 1 ? String(format: "%.0fd", days) : String(format: "%.0fh", max(1, days * 24))
            Text("\(Format.signed(d))/\(period)").font(.caption).monospacedDigit()
                .foregroundStyle(d > 0 ? Color.red : Color.green)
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
