import AppKit
import EventKit

// MARK: - 同步到 macOS 提醒事项(系统会在"今天"列表展示并到点通知)

final class ReminderSync {
    static let shared = ReminderSync()
    private let store = EKEventStore()
    private var warnedDenied = false

    private func requestAccess(_ completion: @escaping (Bool) -> Void) {
        let handler: (Bool, Error?) -> Void = { [weak self] granted, _ in
            DispatchQueue.main.async {
                if !granted { self?.warnDeniedOnce() }
                completion(granted)
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToReminders(completion: handler)
        } else {
            store.requestAccess(to: .reminder, completion: handler)
        }
    }

    private func warnDeniedOnce() {
        guard !warnedDenied else { return }
        warnedDenied = true
        let alert = NSAlert()
        alert.messageText = "无法访问提醒事项"
        alert.informativeText = "请在 系统设置 → 隐私与安全性 → 提醒事项 中允许「简光.便签」,截止日期才能同步到系统待办并通知你。"
        alert.runModal()
    }

    /// 创建或更新提醒,回调返回提醒标识
    func upsert(title: String, due: Date, existingId: String?, completion: @escaping (String?) -> Void) {
        requestAccess { [weak self] granted in
            guard let self, granted else { completion(nil); return }
            let reminder: EKReminder
            if let id = existingId,
               let existing = self.store.calendarItem(withIdentifier: id) as? EKReminder {
                reminder = existing
            } else {
                reminder = EKReminder(eventStore: self.store)
                reminder.calendar = self.store.defaultCalendarForNewReminders()
            }
            reminder.title = title.isEmpty ? "便签事项" : title
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: due)
            reminder.alarms?.forEach { reminder.removeAlarm($0) }
            reminder.addAlarm(EKAlarm(absoluteDate: due))
            do {
                try self.store.save(reminder, commit: true)
                completion(reminder.calendarItemIdentifier)
            } catch {
                completion(nil)
            }
        }
    }

    func setCompleted(id: String, completed: Bool) {
        requestAccess { [weak self] granted in
            guard let self, granted,
                  let reminder = self.store.calendarItem(withIdentifier: id) as? EKReminder else { return }
            reminder.isCompleted = completed
            try? self.store.save(reminder, commit: true)
        }
    }

    func delete(id: String) {
        requestAccess { [weak self] granted in
            guard let self, granted,
                  let reminder = self.store.calendarItem(withIdentifier: id) as? EKReminder else { return }
            try? self.store.remove(reminder, commit: true)
        }
    }
}
