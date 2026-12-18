import Foundation

/// 本地直连播放历史记录（用于 WebDAV / SMB / 直链的「本地继续观看」和断点续播）
struct LocalWatchRecord: Codable, Identifiable, Equatable {
    var id: String { item.id }
    var item: DirectPlayItem
    var positionSeconds: Double
    var durationSeconds: Double
    var updatedAt: Date
    var completed: Bool

    var progressRatio: Double {
        guard durationSeconds > 1 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }
}

enum LocalPlaybackStore {
    static let recordsKey = "tvplayer.localWatchRecords.v1"
    static let tmdbKeyStorage = "tvplayer.tmdbApiKey"
    static let maxRecordCount = 30

    static func loadRecords(defaults: UserDefaults = .standard) -> [LocalWatchRecord] {
        guard let data = defaults.data(forKey: recordsKey),
              let list = try? JSONDecoder().decode([LocalWatchRecord].self, from: data) else {
            return []
        }
        return list.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func saveRecords(_ records: [LocalWatchRecord], defaults: UserDefaults = .standard) {
        let trimmed = Array(records.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxRecordCount))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        defaults.set(data, forKey: recordsKey)
    }

    static func recordProgress(item: DirectPlayItem,
                               position: Double,
                               duration: Double,
                               now: Date = Date(),
                               defaults: UserDefaults = .standard) {
        guard position.isFinite, position > 5 else { return }
        var list = loadRecords(defaults: defaults)
        let isCompleted = duration > 10 && (position / duration) >= 0.92
        let record = LocalWatchRecord(
            item: item,
            positionSeconds: isCompleted ? 0 : position,
            durationSeconds: max(duration, position),
            updatedAt: now,
            completed: isCompleted
        )
        list.removeAll { $0.id == item.id }
        list.insert(record, at: 0)
        saveRecords(list, defaults: defaults)
    }

    static func recentItems(limit: Int = 12, defaults: UserDefaults = .standard) -> [LocalWatchRecord] {
        Array(loadRecords(defaults: defaults).filter { !$0.completed && $0.positionSeconds > 5 }.prefix(limit))
    }

    static func resumeSeconds(for itemId: String, defaults: UserDefaults = .standard) -> Double {
        guard let rec = loadRecords(defaults: defaults).first(where: { $0.id == itemId }),
              !rec.completed else {
            return 0
        }
        return rec.positionSeconds
    }

    static func remove(id: String, defaults: UserDefaults = .standard) {
        var list = loadRecords(defaults: defaults)
        list.removeAll { $0.id == id }
        saveRecords(list, defaults: defaults)
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: recordsKey)
    }

    static func tmdbAPIKey(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: tmdbKeyStorage)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func setTMDBAPIKey(_ key: String, defaults: UserDefaults = .standard) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: tmdbKeyStorage)
        } else {
            defaults.set(trimmed, forKey: tmdbKeyStorage)
        }
    }
}
