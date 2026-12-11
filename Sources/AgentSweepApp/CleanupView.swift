import AgentSweepCore
import AppKit
import SwiftUI

/// Review sheet: one checkbox per safe item, largest first; nothing is selected by default.
/// Selected items move to the Trash only after a second confirmation.
struct CleanupView: View {
    @ObservedObject var model: AppModel
    @State private var selected: Set<String> = []
    @State private var confirming = false
    @State private var working = false

    /// Row height used to size the list to its content, up to `maxListHeight`.
    private let rowHeight: CGFloat = 41
    private let maxListHeight: CGFloat = 360

    private var selection: (count: Int, bytes: Int64) { model.plan.selection(selected) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review cleanup").font(.title2.weight(.semibold))
            Text("Only items from rules marked safe are listed, largest first. Checked items are moved to the Trash, never deleted; you can put them back from Finder.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.lastOutcomes.isEmpty { resultBanner(CleanupSummary(model.lastOutcomes)) }
            if model.plan.items.isEmpty {
                Text("Nothing to clean up right now.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                selectionBar
                list
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.clearOutcomes() }
        .confirmationDialog("Move \(itemCount(selection.count)), \(Format.bytes(selection.bytes)), to the Trash?",
                            isPresented: $confirming) {
            Button("Move to Trash", role: .destructive) {
                let ids = selected
                working = true
                Task {
                    await model.moveToTrash(ids)
                    selected = []
                    working = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each item is checked again before it moves. Nothing is deleted permanently.")
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Text("\(itemCount(model.plan.items.count)) · \(Format.bytes(model.plan.totalBytes))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Select all safe") { change(model.plan.allIDs) }
                .disabled(selected == model.plan.allIDs)
            Button("Select none") { change([]) }
                .disabled(selected.isEmpty)
        }
        .buttonStyle(.link)
        .font(.callout)
    }

    @ViewBuilder
    private var list: some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(model.plan.items) { item in
                row(item).frame(height: rowHeight)
                if item.id != model.plan.items.last?.id { Divider() }
            }
        }
        let height = CGFloat(model.plan.items.count) * rowHeight
        if height > maxListHeight {
            ScrollView { rows }.frame(height: maxListHeight)
        } else {
            rows
        }
    }

    private var footer: some View {
        HStack {
            Group {
                if selection.count == 0 {
                    Text("Nothing selected").foregroundStyle(.secondary)
                } else {
                    Text("\(selection.count) selected · \(Format.bytes(selection.bytes)) will be freed")
                }
            }
            .monospacedDigit()
            Spacer()
            Button("Move to Trash…") { confirming = true }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || working)
        }
    }

    private func change(_ ids: Set<String>) {
        selected = ids
        model.clearOutcomes()
    }

    private func row(_ item: CleanupItem) -> some View {
        Toggle(isOn: Binding(get: { selected.contains(item.id) },
                             set: { on in
                                 var s = selected
                                 if on { s.insert(item.id) } else { s.remove(item.id) }
                                 change(s)
                             })) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.home?.display(item.path) ?? item.path).lineLimit(1).truncationMode(.middle)
                    Text([item.tool, item.reason].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(Format.bytes(item.bytes)).monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
    }

    private func resultBanner(_ s: CleanupSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if s.movedCount > 0 {
                HStack(alignment: .firstTextBaseline) {
                    Label("Moved \(itemCount(s.movedCount)) · \(Format.bytes(s.movedBytes)) to the Trash. You can put them back from Finder.",
                          systemImage: "checkmark.circle.fill")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Trash") { model.openTrash() }
                }
            }
            if !s.notMoved.isEmpty {
                Label("\(itemCount(s.notMoved.count)) not moved:", systemImage: "exclamationmark.triangle.fill")
                ForEach(s.notMoved, id: \.id) { o in
                    Text("\(o.path.isEmpty ? o.id : (model.home?.display(o.path) ?? o.path)) — \(o.detail ?? o.status.rawValue)")
                        .font(.caption).lineLimit(2)
                }
            }
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }

    private func itemCount(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }
}
