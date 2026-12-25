import Contacts
import XCTest
@testable import Rapture

/// Settings files written before setup existed: every value keeps its key and
/// its meaning, and the two new settings start where nothing changes.
@MainActor
final class OldSettingsFilesTests: XCTestCase {

    /// A complete settings.json as 1.0.153 writes it, with every value away
    /// from its default.
    private let from1_0_153 = """
    {
      "aiEnginePreference": "claude",
      "aiTriageEnabled": true,
      "allowSMS": true,
      "allowedHandles": ["+15555550123", "friend@example.com"],
      "autoTranscribeSocialVideos": false,
      "autoTranscribeYouTube": false,
      "calendarHandoffEnabled": true,
      "calendarID": "cal-1",
      "claudeModel": "claude-haiku-4-5",
      "launchAtLogin": false,
      "linkEnrichmentEnabled": true,
      "outputFolder": "file:///Volumes/Backup/Notes/",
      "paused": true,
      "relayEnabled": false,
      "remindersHandoffEnabled": true,
      "remindersListID": "list-1",
      "replyMode": "errorsOnly",
      "seedScaffold": true,
      "transcriptPipelineFolder": "~/pipeline",
      "triageMode": "raw",
      "vaultBackupWarningsEnabled": true
    }
    """

    func testEveryOldValueSurvives() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(from1_0_153.utf8))
        XCTAssertEqual(s, Settings(
            outputFolder: URL(string: "file:///Volumes/Backup/Notes/"),
            allowedHandles: ["+15555550123", "friend@example.com"], allowSMS: true, launchAtLogin: false,
            paused: true, replyMode: .errorsOnly, seedScaffold: true, relayEnabled: false, triageMode: .raw,
            remindersHandoffEnabled: true, calendarHandoffEnabled: true, remindersListID: "list-1", calendarID: "cal-1",
            aiTriageEnabled: true, linkEnrichmentEnabled: true, vaultBackupWarningsEnabled: true,
            aiEnginePreference: .claude, claudeModel: .haiku45, autoTranscribeYouTube: false,
            autoTranscribeSocialVideos: false, transcriptPipelineFolder: "~/pipeline"))
        XCTAssertTrue(s.readMessages, "texts keep being saved")
        XCTAssertEqual(s.allowedNames, [:])
    }

    func testWrittenFilesKeepEveryOldKey() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(from1_0_153.utf8))
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        let old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(from1_0_153.utf8)) as? [String: Any])
        for (key, value) in old {
            XCTAssertEqual(written[key] as? NSObject, value as? NSObject, key)
        }
        XCTAssertEqual(Set(written.keys).subtracting(old.keys), ["readMessages", "allowedNames"])
    }

    func testAnEmptyFileStillHasTheOldDefaults() throws {
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)), Settings())
    }

    func testADamagedMessagesSwitchDoesNotResetTheFile() throws {
        for damaged in [#""yes""#, "7", "[]", "null"] {
            let json = #"{"allowedHandles":["a@b.co"],"replyMode":"off","paused":true,"readMessages":"# + damaged + "}"
            let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
            XCTAssertTrue(s.readMessages, damaged)
            XCTAssertEqual(s.allowedHandles, ["a@b.co"], damaged)
            XCTAssertEqual(s.replyMode, .off, damaged)
            XCTAssertTrue(s.paused, damaged)
        }
    }

    func testDamagedNamesDoNotResetTheFile() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"allowedHandles":["a@b.co"],"allowedNames":[1,2]}"#.utf8))
        XCTAssertEqual(s.allowedHandles, ["a@b.co"])
        XCTAssertEqual(s.allowedNames, [:])
    }

    // MARK: - Names of other people

    func testAPickedPersonKeepsTheirNameAndTheSameStoredNumber() {
        var s = Settings()
        AllowlistInput.add("+1 (555) 555-0123", name: "Sam Rivera", to: &s)
        XCTAssertEqual(s.allowedHandles, ["+15555550123"])
        XCTAssertEqual(s.allowedNames, ["+15555550123": "Sam Rivera"])

        AllowlistInput.add("+15555550123", name: nil, to: &s)
        XCTAssertEqual(s.allowedHandles.count, 1)
        XCTAssertEqual(s.allowedNames["+15555550123"], "Sam Rivera", "typing the number again keeps the name")

        AllowlistInput.add("Friend@Example.com", name: nil, to: &s)
        AllowlistInput.add("friend@example.com", name: "Kim", to: &s)
        XCTAssertEqual(s.allowedHandles, ["+15555550123", "Friend@Example.com"])
        XCTAssertEqual(s.allowedNames["Friend@Example.com"], "Kim", "the name belongs to the entry that is stored")

        AllowlistInput.remove("+15555550123", from: &s)
        XCTAssertEqual(s.allowedHandles, ["Friend@Example.com"])
        XCTAssertNil(s.allowedNames["+15555550123"])
    }

    func testThePickerGivesANumberOrAnAddressAndNothingElse() {
        XCTAssertEqual(ContactPickerAnchor.Coordinator.handle(of: CNPhoneNumber(stringValue: "(555) 555-0123")), "(555) 555-0123")
        XCTAssertEqual(ContactPickerAnchor.Coordinator.handle(of: "a@example.com" as NSString), "a@example.com")
        XCTAssertNil(ContactPickerAnchor.Coordinator.handle(of: nil))
        let contact = CNMutableContact()
        contact.givenName = "Sam"
        contact.familyName = "Rivera"
        XCTAssertEqual(ContactPickerAnchor.Coordinator.name(of: contact), "Sam Rivera")
        XCTAssertNil(ContactPickerAnchor.Coordinator.name(of: CNMutableContact()))
    }
}
