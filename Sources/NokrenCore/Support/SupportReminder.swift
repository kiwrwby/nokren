import Foundation

/// All thresholds live here. The reminder is one inline card, never a dialog, notification or banner.
public struct SupportReminderPolicy: Sendable, Equatable {
    public var minimumDaysSinceFirstUse = 21
    public var minimumActiveDays = 10
    public var minimumCompletedOperations = 15
    public var daysBetweenAppearances = 90
    public var daysAfterDismissal = 180

    public static let standard = SupportReminderPolicy()

    public init() {}

    public func isDue(_ usage: SupportUsage, now: Date, isBusy: Bool) -> Bool {
        guard !isBusy, !usage.suppressed, let firstUse = usage.firstUse else { return false }
        guard now >= firstUse.addingTimeInterval(Self.days(minimumDaysSinceFirstUse)),
              usage.activeDays.count >= minimumActiveDays,
              usage.completedOperations >= minimumCompletedOperations
        else { return false }
        if let shown = usage.lastShown, now < shown.addingTimeInterval(Self.days(daysBetweenAppearances)) { return false }
        if let dismissed = usage.lastDismissed, now < dismissed.addingTimeInterval(Self.days(daysAfterDismissal)) { return false }
        return true
    }

    static func days(_ count: Int) -> TimeInterval { TimeInterval(count) * 86_400 }
}

/// Local only. Only successfully finished operations count, never time the app is open.
public struct SupportUsage: Codable, Sendable, Equatable {
    public var firstUse: Date?
    public var activeDays: [String] = []
    public var completedOperations = 0
    /// So a job seen by two surfaces counts once.
    public var recentOperations: [UUID] = []
    public var lastShown: Date?
    public var lastDismissed: Date?
    public var suppressed = false

    static let keptDays = 64
    static let keptOperations = 256

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        firstUse = try container.decodeIfPresent(Date.self, forKey: .firstUse)
        activeDays = try container.decodeIfPresent([String].self, forKey: .activeDays) ?? []
        completedOperations = try container.decodeIfPresent(Int.self, forKey: .completedOperations) ?? 0
        recentOperations = try container.decodeIfPresent([UUID].self, forKey: .recentOperations) ?? []
        lastShown = try container.decodeIfPresent(Date.self, forKey: .lastShown)
        lastDismissed = try container.decodeIfPresent(Date.self, forKey: .lastDismissed)
        suppressed = try container.decodeIfPresent(Bool.self, forKey: .suppressed) ?? false
    }

    @discardableResult
    public mutating func recordOperation(_ operation: UUID, at date: Date, calendar: Calendar = .current) -> Bool {
        guard !recentOperations.contains(operation) else { return false }
        recentOperations.append(operation)
        if recentOperations.count > Self.keptOperations { recentOperations.removeFirst(recentOperations.count - Self.keptOperations) }
        completedOperations += 1
        if firstUse == nil { firstUse = date }
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
        if !activeDays.contains(day) {
            activeDays.append(day)
            activeDays.sort()
            if activeDays.count > Self.keptDays { activeDays.removeFirst(activeDays.count - Self.keptDays) }
        }
        return true
    }
}

/// A locked read-modify-write, so two processes finishing jobs at once don't lose a count.
public struct SupportUsageStore: Sendable {
    public let fileURL: URL

    /// `NOKREN_SUPPORT_FILE` redirects it (tests that run the CLI).
    public static var defaultURL: URL {
        if let path = ProcessInfo.processInfo.environment["NOKREN_SUPPORT_FILE"], !path.isEmpty { return URL(filePath: path) }
        return URL.applicationSupportDirectory.appending(path: "Nokren/support.json")
    }

    public init(fileURL: URL = SupportUsageStore.defaultURL) {
        self.fileURL = fileURL
    }

    public func load() -> SupportUsage {
        guard let data = try? Data(contentsOf: fileURL) else { return SupportUsage() }
        // A damaged file starts over rather than failing: it only gates an optional reminder.
        return (try? JSONDecoder().decode(SupportUsage.self, from: data)) ?? SupportUsage()
    }

    /// Failures are dropped: losing a count must never fail the operation that produced it.
    @discardableResult
    public func update(_ change: (inout SupportUsage) -> Void) -> SupportUsage {
        let folder = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lock = open(fileURL.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        var usage = load()
        change(&usage)
        if let data = try? JSONEncoder().encode(usage) { try? data.write(to: fileURL, options: .atomic) }
        return usage
    }

    public func recordOperation(_ operation: UUID, at date: Date = Date()) {
        update { $0.recordOperation(operation, at: date) }
    }

    /// Ends the reminders once `open` has shown the support page. If it throws, nothing changes.
    public func suppress(isolation: isolated (any Actor)? = #isolation, after open: () async throws -> Void) async rethrows {
        try await open()
        update { $0.suppressed = true }
    }
}

/// Set at build time (`NOKREN_SUPPORT_URL`); nil means nothing in the app offers to support.
public enum SupportDestination {
    public static func url(infoValue: Any?) -> URL? {
        guard let text = (infoValue as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty,
              let url = URL(string: text, encodingInvalidCharacters: false), url.scheme == "https",
              // "https://github.com@example.com" opens example.com.
              url.host()?.isEmpty == false, url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }

    /// A build can point elsewhere; its button must not promise GitHub.
    public static func isGitHubSponsors(_ url: URL) -> Bool {
        url.host() == "github.com" && url.path().hasPrefix("/sponsors/")
    }
}
