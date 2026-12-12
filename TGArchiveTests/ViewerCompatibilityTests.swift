import Foundation
import Testing
@testable import TGArchive

@Suite("Viewer API compatibility")
struct ViewerCompatibilityTests {
    // The fixture capture script replaces Fixtures/*.json, so keep these synthetic pages here.
    private static let legacy = #"""
    [
      {
        "id": 3, "date": "2026-10-07T13:48:00", "text": "Photo",
        "edit_date": "2026-10-07T13:49:00", "edit_hide": 0, "version_count": 0,
        "is_outgoing": 1, "is_pinned": 0, "is_deleted": 1, "deleted_at": "2026-10-07T13:50:00.250000",
        "media": {"id": "3_photo", "type": "photo", "downloaded": 1, "no_download": 0}
      },
      {
        "id": 2, "date": "2026-10-07T13:47:00", "edit_date": "2026-10-07T13:48:00", "edit_hide": 1,
        "is_outgoing": 0, "is_pinned": 1, "is_deleted": 0,
        "raw_data": {"poll": {"question": "Ready?", "closed": 0, "multiple_choice": 0, "quiz": 1,
          "results": {"results": [{"option": "MA==", "correct": 1}]}}},
        "snapshots": {"poll": {"observed_at": "2026-10-07T13:49:00", "differs_from_first": 1,
          "payload": {"closed": 1}}}
      },
      {
        "id": 1, "date": "2026-10-07T13:46:00", "edit_date": "2026-10-07T13:47:00",
        "edit_hide": 1, "version_count": 2
      }
    ]
    """#

    private static let v10 = #"""
    [
      {
        "id": 3, "date": "2026-10-07T13:48:00+00:00", "text": "Photo",
        "edit_date": "2026-10-07T13:49:00Z", "edit_hide": false, "version_count": 0,
        "is_outgoing": true, "is_pinned": false, "is_deleted": true, "deleted_at": "2026-10-07T13:50:00.250000+00:00",
        "media": {"id": "3_photo", "type": "photo", "downloaded": true, "no_download": false}
      },
      {
        "id": 2, "date": "2026-10-07T13:47:00Z", "edit_date": "2026-10-07T13:48:00Z", "edit_hide": true,
        "is_outgoing": false, "is_pinned": true, "is_deleted": false,
        "raw_data": {"poll": {"question": "Ready?", "closed": false, "multiple_choice": false, "quiz": true,
          "results": {"results": [{"option": "MA==", "correct": true}]}}},
        "snapshots": {"poll": {"observed_at": "2026-10-07T13:49:00+00:00", "differs_from_first": true,
          "payload": {"closed": true}}}
      },
      {
        "id": 1, "date": "2026-10-07T13:46:00Z", "edit_date": "2026-10-07T13:47:00Z",
        "edit_hide": true, "version_count": 2
      }
    ]
    """#

    @Test("Both message pages keep every row, edit mark and nested flag")
    func messagePages() throws {
        let legacy = try ArchiveDecoder.decode(MessagePage.self, from: Data(Self.legacy.utf8))
        let current = try ArchiveDecoder.decode(MessagePage.self, from: Data(Self.v10.utf8))
        #expect(legacy.dropped == 0)
        #expect(current.dropped == 0)
        for page in [legacy, current] {
            #expect(page.messages.map(\.id) == [3, 2, 1])
            #expect(page.messages.map(\.isEdited) == [true, false, true])
            let photo = try #require(page.messages.first)
            #expect(photo.date == Date(timeIntervalSince1970: 1_791_380_880))
            #expect(photo.deletedAt == Date(timeIntervalSince1970: 1_791_381_000.25))
            #expect(photo.isOutgoing && photo.isDeleted && !photo.isPinned)
            #expect(photo.media?.downloaded == true)
            #expect(photo.media?.noDownload == false)

            let message = try #require(page.messages.first { $0.id == 2 })
            let poll = try #require(message.rawData?.poll)
            #expect(poll.closed == false)
            #expect(poll.multipleChoice == false)
            #expect(poll.quiz == true)
            #expect(poll.results?.results?.first?.correct == true)
            let snapshot = try #require(message.snapshots?.poll)
            #expect(snapshot.differsFromFirst == true)
            #expect(snapshot.payload?.closed == true)
            #expect(snapshot.payload?.quiz == nil)
        }
        #expect(legacy == current)
    }

    @Test("The strict array decoder accepts both edit_hide formats")
    func messageArrays() throws {
        for json in [Self.legacy, Self.v10] {
            let messages = try ArchiveDecoder.decode([Message].self, from: Data(json.utf8))
            #expect(messages.map(\.isEdited) == [true, false, true])
        }
    }

    @Test("Login, auth check and stats accept integer and boolean flags")
    func viewerFlags() throws {
        for (yes, no) in [("1", "0"), ("true", "false")] {
            let auth = #"""
            {"authenticated": \#(yes), "auth_required": \#(yes), "no_download": \#(no),
             "setup_required": \#(no), "proxy_auth": \#(yes)}
            """#
            let check = try ArchiveDecoder.decode(AuthCheck.self, from: Data(auth.utf8))
            #expect(check.authenticated && check.authRequired)
            #expect(check.noDownload == false)
            #expect(check.setupRequired == false)
            #expect(check.proxyAuth == true)

            let login = #"{"success": \#(yes), "no_download": \#(yes)}"#
            let response = try ArchiveDecoder.decode(LoginResponse.self, from: Data(login.utf8))
            #expect(response.success == true)
            #expect(response.noDownload == true)

            let stats = #"{"show_stats": \#(no)}"#
            #expect(try ArchiveDecoder.decode(ArchiveStats.self, from: Data(stats.utf8)).showStats == false)
        }
    }

    @Test("Missing and null flags preserve optional values and fail required auth checks")
    func absentFlags() throws {
        for json in [#"{"authenticated": true, "auth_required": false}"#,
                     #"{"authenticated": true, "auth_required": false, "no_download": null}"#] {
            let check = try ArchiveDecoder.decode(AuthCheck.self, from: Data(json.utf8))
            #expect(check.noDownload == nil)
        }
        for json in [#"{"authenticated": true}"#, #"{"auth_required": true}"#,
                     #"{"authenticated": null, "auth_required": true}"#,
                     #"{"authenticated": true, "auth_required": null}"#,
                     #"{"authenticated": 2, "auth_required": true}"#,
                     #"{"authenticated": true, "auth_required": "false"}"#] {
            #expect(throws: APIError.self) { try ArchiveDecoder.decode(AuthCheck.self, from: Data(json.utf8)) }
        }
    }
}
