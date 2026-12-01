import Foundation
@preconcurrency import UserNotifications

/// A local notification for the end of a focus phase.
struct FocusAlert: Equatable, Sendable {
    let id: String
    let fireDate: Date
    let title: String
    let body: String
}

/// Which alerts a focus session needs (R-03). Pure, so it's testable.
///
/// The OS delivers them even when the app is suspended or killed, so the
/// end of a work interval is announced on time; the core credits the time
/// at that deadline when the app next reads the session. The end of the
/// break that follows is scheduled up front too, since the app may not run
/// when that break starts.
enum FocusAlerts {
    static let phaseEnd = "focus.phaseEnd"
    static let breakEnd = "focus.breakEnd"
    static let all = [phaseEnd, breakEnd]

    static func plan(for session: FocusSessionItem?, now: Date) -> [FocusAlert] {
        guard let session, let end = session.phaseEndsAt, end > now else { return [] }
        if session.isOnBreak {
            return [breakOver(at: end)]
        }
        if session.isLastInterval {
            return [FocusAlert(
                id: phaseEnd, fireDate: end, title: "Focus complete",
                body: "Nice work. Your focus time is logged."
            )]
        }
        let isLong = (session.completedCycles + 1) % max(session.cyclesBeforeLongBreak, 1) == 0
        let breakMinutes = isLong ? session.longBreakMinutes : session.shortBreakMinutes
        return [
            FocusAlert(
                id: phaseEnd, fireDate: end, title: "Time for a break",
                body: "Focus interval done. Take \(breakMinutes) minutes."
            ),
            breakOver(at: end.addingTimeInterval(TimeInterval(breakMinutes) * 60)),
        ]
    }

    private static func breakOver(at date: Date) -> FocusAlert {
        FocusAlert(
            id: breakEnd, fireDate: date, title: "Break's over",
            body: "Start your next focus interval when you're ready."
        )
    }
}

/// Where focus alerts are delivered; the system notification center in the
/// app, a fake in tests.
protocol FocusAlertCenter: Sendable {
    func authorize() async -> Bool
    func replace(ids: [String], with alerts: [FocusAlert]) async throws
}

/// Schedules focus alerts with `UNUserNotificationCenter`.
struct SystemFocusAlertCenter: FocusAlertCenter {
    func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        @unknown default: return false
        }
    }

    func replace(ids: [String], with alerts: [FocusAlert]) async throws {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let interval = max(1, alert.fireDate.timeIntervalSinceNow)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            try await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: trigger))
        }
    }
}

/// Schedules nothing (UI tests, previews).
struct SilentFocusAlertCenter: FocusAlertCenter {
    func authorize() async -> Bool { true }
    func replace(ids: [String], with alerts: [FocusAlert]) async throws {}
}

/// Shows focus alerts as banners while the app is in front too.
final class FocusAlertPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = FocusAlertPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
