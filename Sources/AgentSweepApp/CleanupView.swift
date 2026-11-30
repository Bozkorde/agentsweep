import AgentSweepCore
import SwiftUI

/// Review sheet: one checkbox per safe item; nothing is selected by default.
/// Selected items move to the Trash only after a second confirmation.
struct CleanupView: View {
    @ObservedObject var model: AppModel
    @State private var selected: Set<String> = []
    @State private var confirming = false
    @State private var working = false

    private var selectedBytes: Int64 {
        model.plan.items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review cleanup").font(.title2.weight(.semibold))
            Text("Only items from rules marked safe are listed. Checked items are moved to the Trash, never deleted; you can put them back from Finder.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.plan.items) { item in
                        row(item)
                        Divider()
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(minHeight: 220)
            if !model.lastOutcomes.isEmpty { outcomes }
            HStack {
                Text("\(selected.count) selected · \(Format.bytes(selectedBytes))").monospacedDigit()
                Spacer()
                Button("Select none") { selected = [] }.disabled(selected.isEmpty)
                Button("Move to Trash…") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || working)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
        .confirmationDialog("Move \(selected.count) item(s), \(Format.bytes(selectedBytes)), to the Trash?",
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

    private func row(_ item: CleanupItem) -> some View {
        Toggle(isOn: Binding(get: { selected.contains(item.id) },
                             set: { on in if on { selected.insert(item.id) } else { selected.remove(item.id) } })) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.home?.display(item.path) ?? item.path).lineLimit(1).truncationMode(.middle)
                    Text([item.tool, item.reason].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.bytes(item.bytes)).monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
    }

    private var outcomes: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.lastOutcomes, id: \.id) { o in
                Text("\(o.status == .trashed ? "Moved" : o.status.rawValue): \(model.home?.display(o.path) ?? o.path)\(o.detail.map { " — \($0)" } ?? "")")
                    .font(.caption).foregroundStyle(o.status == .trashed ? Color.secondary : Color.red)
            }
        }
    }
}
