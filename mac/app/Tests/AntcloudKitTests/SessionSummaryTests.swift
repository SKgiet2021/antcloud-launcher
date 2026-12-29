import Darwin
import Foundation
import Testing
@testable import AntcloudKit

private let zone = TimeZone(secondsFromGMT: 0)!

private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.timeZone = zone
    return Calendar(identifier: .gregorian).date(from: components)!
}

@Suite struct SessionSummaryTests {
    @Test func summaryFileHasOnlyTheFiveFieldsAndIsPrivate() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("antcloud-summary-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let summary = SessionSummary(
            state: .starting,
            placeInLine: 3,
            minutesLeft: 312,
            onSince: utc(2026, 12, 26, 15, 15),
            checkedAt: utc(2026, 12, 26, 18, 0)
        )
        #expect(SummaryFile.write(summary, home: home))

        let url = SummaryFile.url(home: home)
        #expect(url.path == home.path + "/Library/Application Support/Antcloud/widget/summary.json")
        let data = try Data(contentsOf: url)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == Set(["state", "placeInLine", "minutesLeft", "onSince", "checkedAt"]))
        #expect(object["state"] as? String == "starting")
        #expect(object["placeInLine"] as? Int == 3)
        #expect(object["minutesLeft"] as? Int == 312)

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(SummaryFile.read(home: home) == summary)
    }

    @Test func summaryFileKeepsTheLastGoodFileAndHandlesMissingOrBrokenData() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("antcloud-summary-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(SummaryFile.read(home: home) == nil)

        let first = SessionSummary(state: .off, checkedAt: utc(2026, 12, 26, 18, 0))
        #expect(SummaryFile.write(first, home: home))
        #expect(SummaryFile.read(home: home) == first)

        #expect(SummaryFile.write(SessionSummary(state: .streaming, minutesLeft: 42, checkedAt: utc(2026, 12, 26, 18, 1)), home: home))
        #expect(SummaryFile.read(home: home)?.state == .streaming)

        try Data("not json".utf8).write(to: SummaryFile.url(home: home))
        #expect(SummaryFile.read(home: home) == nil)

        let fileAsHome = home.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: fileAsHome)
        #expect(!SummaryFile.write(first, home: fileAsHome))
        #expect(SummaryFile.read(home: fileAsHome) == nil)
    }

    @Test func homeDirectoryComesFromTheAccountDatabase() {
        if let account = getpwuid(getuid()), let directory = account.pointee.pw_dir {
            #expect(SummaryFile.homeDirectory().path == String(cString: directory))
        }
    }

    @Test func sameMeaningIgnoresOnlyTheCheckTime() {
        let first = SessionSummary(
            state: .streaming,
            placeInLine: nil,
            minutesLeft: 42,
            onSince: utc(2026, 12, 26, 15, 15),
            checkedAt: utc(2026, 12, 26, 18, 0)
        )
        let second = SessionSummary(
            state: .streaming,
            placeInLine: nil,
            minutesLeft: 42,
            onSince: utc(2026, 12, 26, 15, 15),
            checkedAt: utc(2026, 12, 26, 18, 1)
        )
        #expect(first.sameMeaning(as: second))

        var changed = second
        changed.minutesLeft = 41
        #expect(!first.sameMeaning(as: changed))
        changed = second
        changed.state = .kept
        #expect(!first.sameMeaning(as: changed))
        changed = second
        changed.placeInLine = -1
        #expect(!first.sameMeaning(as: changed))
        changed = second
        changed.onSince = nil
        #expect(!first.sameMeaning(as: changed))
    }

    @Test func spokenAndShortDurationsUsePlainWords() {
        #expect(SummaryText.spokenMinutes(0) == "0 minutes")
        #expect(SummaryText.spokenMinutes(1) == "1 minute")
        #expect(SummaryText.spokenMinutes(46) == "46 minutes")
        #expect(SummaryText.spokenMinutes(60) == "1 hour")
        #expect(SummaryText.spokenMinutes(61) == "1 hour and 1 minute")
        #expect(SummaryText.spokenMinutes(312) == "5 hours and 12 minutes")

        #expect(SummaryText.left(minutes: 0) == "No time left")
        #expect(SummaryText.left(minutes: 46) == "46m left")
        #expect(SummaryText.left(minutes: 312) == "5h 12m left")
    }

    @Test func datePhraseUsesTodayYesterdayAndTheDate() {
        let now = utc(2026, 12, 26, 18, 0)
        #expect(SummaryText.datePhrase(utc(2026, 12, 26, 15, 15), now: now, timeZone: zone) == "3:15 pm")
        #expect(SummaryText.datePhrase(utc(2026, 12, 25, 23, 20), now: now, timeZone: zone) == "yesterday at 11:20 pm")
        #expect(SummaryText.datePhrase(utc(2025, 11, 3, 15, 15), now: utc(2025, 11, 6, 10, 0), timeZone: zone)
            == "Mon 3 Nov at 3:15 pm")
    }
}
