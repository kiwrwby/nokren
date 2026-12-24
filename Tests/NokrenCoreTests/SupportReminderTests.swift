import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import NokrenCore

struct SupportReminderTests {
    let policy = SupportReminderPolicy.standard
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func day(_ n: Int) -> Date { start.addingTimeInterval(TimeInterval(n) * 86_400) }

    /// `operations` finished operations spread over `activeDays` distinct days starting at `start`.
    func usage(operations: Int = 15, activeDays: Int = 10) -> SupportUsage {
        var usage = SupportUsage()
        for index in 0..<operations {
            usage.recordOperation(UUID(), at: day(index % activeDays), calendar: calendar)
        }
        return usage
    }

    @Test func dueOnlyOnceEveryThresholdIsMet() {
        let ready = usage()
        #expect(policy.isDue(ready, now: day(21), isBusy: false))
        #expect(!policy.isDue(ready, now: day(21).addingTimeInterval(-1), isBusy: false), "21 days since first use")
        #expect(!policy.isDue(usage(operations: 14), now: day(30), isBusy: false), "15 operations")
        #expect(!policy.isDue(usage(operations: 15, activeDays: 9), now: day(30), isBusy: false), "10 active days")
        #expect(!policy.isDue(SupportUsage(), now: day(400), isBusy: false), "no use, no reminder")
    }

    @Test func neverWhileWorkIsRunning() {
        #expect(!policy.isDue(usage(), now: day(30), isBusy: true))
    }

    @Test func idleTimeDoesNotCountAsUse() {
        // Many operations on one day are one active day, however long the app stays open afterwards.
        var oneDay = SupportUsage()
        for _ in 0..<50 { oneDay.recordOperation(UUID(), at: start, calendar: calendar) }
        #expect(oneDay.activeDays.count == 1)
        #expect(!policy.isDue(oneDay, now: day(365), isBusy: false))
    }

    @Test func theSameOperationCountsOnce() {
        var counted = SupportUsage()
        let job = UUID()
        let first = counted.recordOperation(job, at: start, calendar: calendar)
        let again = counted.recordOperation(job, at: day(1), calendar: calendar)
        #expect(first && !again)
        #expect(counted.completedOperations == 1 && counted.activeDays.count == 1)
    }

    @Test func appearsAtMostEveryNinetyDays() {
        var shown = usage()
        shown.lastShown = day(21)
        #expect(!policy.isDue(shown, now: day(21 + 89), isBusy: false))
        #expect(policy.isDue(shown, now: day(21 + 90), isBusy: false))
    }

    @Test func notNowWaitsHalfAYear() {
        var dismissed = usage()
        dismissed.lastShown = day(21)
        dismissed.lastDismissed = day(22)
        #expect(!policy.isDue(dismissed, now: day(22 + 179), isBusy: false))
        #expect(policy.isDue(dismissed, now: day(22 + 180), isBusy: false))
    }

    @Test func neverShowAgainAndSupportingAreForever() {
        var suppressed = usage()
        suppressed.suppressed = true
        #expect(!policy.isDue(suppressed, now: day(10_000), isBusy: false))
    }

    @Test func storePersistsAcrossInstancesAndSurvivesDamage() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokren-support-\(UUID().uuidString)/support.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = SupportUsageStore(fileURL: file)
        store.recordOperation(UUID(), at: start)
        store.update { $0.lastDismissed = self.day(3) }
        let reloaded = SupportUsageStore(fileURL: file).load()
        #expect(reloaded.completedOperations == 1 && reloaded.lastDismissed == day(3) && reloaded.firstUse == start)

        try Data("{ not json".utf8).write(to: file)
        #expect(SupportUsageStore(fileURL: file).load() == SupportUsage())
    }

    @Test func concurrentWritersLoseNoCount() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokren-support-\(UUID().uuidString)/support.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        // Separate store values and file descriptors, as the app and the CLI would have.
        DispatchQueue.concurrentPerform(iterations: 64) { _ in SupportUsageStore(fileURL: file).recordOperation(UUID()) }
        #expect(SupportUsageStore(fileURL: file).load().completedOperations == 64)
    }

    @Test func storageStaysBounded() {
        var busy = SupportUsage()
        for index in 0..<1_000 { busy.recordOperation(UUID(), at: day(index), calendar: calendar) }
        #expect(busy.completedOperations == 1_000)
        #expect(busy.recentOperations.count == SupportUsage.keptOperations && busy.activeDays.count == SupportUsage.keptDays)
    }

    @Test func onlyAnHTTPSDestinationEnablesSupport() {
        #expect(SupportDestination.url(infoValue: nil) == nil)
        #expect(SupportDestination.url(infoValue: "") == nil)
        #expect(SupportDestination.url(infoValue: "$(NOKREN_SUPPORT_URL)") == nil)
        #expect(SupportDestination.url(infoValue: "http://example.com/donate") == nil)
        #expect(SupportDestination.url(infoValue: "https://example.com/donate")?.host() == "example.com")
    }

    @Test(arguments: ["https://", "https:///sponsors", "https://github.com@example.com/", "https://user:pw@example.com/", "https://exa mple.com/",
                      "https://example.com/a b", "javascript:alert(1)", "file:///etc/passwd", "github.com/sponsors/kiwrwby", "x-apple.systempreferences:com.apple.preference"])
    func malformedAndUnsafeDestinationsAreRefused(text: String) {
        #expect(SupportDestination.url(infoValue: text) == nil)
    }

    @Test func onlyGitHubSponsorsIsNamedSo() throws {
        let named = ["https://github.com/sponsors/kiwrwby": true, "https://github.com/kiwrwby": false,
                     "https://example.com/sponsors/kiwrwby": false, "https://github.com.example.com/sponsors/kiwrwby": false]
        for (text, expected) in named {
            #expect(SupportDestination.isGitHubSponsors(try #require(URL(string: text))) == expected, "\(text)")
        }
    }

    /// The address in project.yml: ours, and nothing appended that could identify or track anyone.
    @Test func theDefaultDestinationIsPlain() throws {
        let project = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../project.yml"), encoding: .utf8)
        let setting = try #require(project.firstMatch(of: /NOKREN_SUPPORT_URL: (\S+)/)).1
        let url = try #require(SupportDestination.url(infoValue: String(setting)))
        #expect(url.absoluteString == "https://github.com/sponsors/kiwrwby")
    }

    @Test func remindersEndOnlyWhenThePageOpened() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokren-support-\(UUID().uuidString)/support.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = SupportUsageStore(fileURL: file)
        let ready = usage()
        store.update { $0 = ready }

        await #expect(throws: CocoaError.self) { try await store.suppress { throw CocoaError(.fileNoSuchFile) } }
        #expect(store.load() == ready)
        #expect(policy.isDue(store.load(), now: day(30), isBusy: false))

        await store.suppress {}
        #expect(SupportUsageStore(fileURL: file).load().suppressed)
    }

    /// The CLI counts its own successful jobs, into the file NOKREN_SUPPORT_FILE names.
    @Test func cliCountsSuccessfulJobsOnly() async throws {
        let bundlePath = try #require(ProcessInfo.processInfo.arguments.first { $0.contains(".xctest/") })
        let bundleEnd = try #require(bundlePath.range(of: ".xctest/")).lowerBound
        let nokren = URL(filePath: String(bundlePath[..<bundleEnd])).deletingLastPathComponent().appending(path: "nokren")
        try #require(FileManager.default.isExecutableFile(atPath: nokren.path), "build the nokren product first (swift build)")
        let folder = FileManager.default.temporaryDirectory.appending(path: "nokren-support-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "support.json")
        let environment = ProcessInfo.processInfo.environment.merging(["NOKREN_SUPPORT_FILE": file.path]) { $1 }

        let png = folder.appending(path: "dot.png")
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        let bogus = folder.appending(path: "bogus.png")
        try Data("no".utf8).write(to: bogus)

        let result = try await ProcessRunner.run(nokren, arguments: ["convert", "--format", "jpeg", "--to", folder.appending(path: "out").path, png.path, bogus.path],
                                                 environment: environment)
        #expect(result.exitCode == 1, "one of two jobs fails")
        #expect(SupportUsageStore(fileURL: file).load().completedOperations == 1)
    }
}
