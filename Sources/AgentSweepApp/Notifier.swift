import AgentSweepCore
import Foundation
import UserNotifications

/// Local notifications for new fast-growth alerts. Needs a real app bundle
/// (an unbundled `swift run` binary has no bundle id), so it is a no-op otherwise.
@MainActor
final class Notifier {
    private var authorized: Bool?

    var available: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func notify(_ alerts: [GrowthAlert], home: HomeContext) {
        guard available, !alerts.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let send = {
            for a in alerts {
                let content = UNMutableNotificationContent()
                content.title = "Fast-growing: \((a.path as NSString).lastPathComponent)"
                content.body = "\(home.display(a.path)) grew \(Format.signed(a.grownBytes)) (\(Format.bytes(Int64(a.bytesPerDay)))/day)."
                center.add(UNNotificationRequest(identifier: a.id, content: content, trigger: nil))
            }
        }
        if authorized == true { send(); return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                self.authorized = granted
                if granted { send() }
            }
        }
    }
}
