import Foundation
import Testing
@testable import AntcloudKit

struct FileDropTests {
    @Test func onlyLocalFilePathsAreTaken() {
        let urls = [
            URL(fileURLWithPath: "/Users/me/photo.jpg"),
            URL(string: "https://antcloud.co")!,
            URL(fileURLWithPath: "/Users/me/My Folder/report.pdf"),
        ]
        #expect(DroppedFiles.filePaths(from: urls) == [
            "/Users/me/photo.jpg",
            "/Users/me/My Folder/report.pdf",
        ])
    }

    @Test func aRemoteFileURLCannotSelectTheLocalCopy() {
        let remote = URL(string: "file://server/private/report.pdf")!
        let local = URL(string: "file://localhost/tmp/my%20%23%E2%98%83.txt")!
        #expect(DroppedFiles.filePaths(from: [remote, local]) == ["/tmp/my #☃.txt"])
    }

    @Test func aFolderIsStillALocalPath() {
        let folder = URL(fileURLWithPath: "/Users/me/Downloads/Photos", isDirectory: true)
        #expect(DroppedFiles.filePaths(from: [folder]) == ["/Users/me/Downloads/Photos"])
    }

    @Test func theKeepOnButtonCancelsTheTurnOff() {
        #expect(TurnOffNotice.kind == "turnoff")
        #expect(TurnOffNotice.engineMethod(actionIdentifier: TurnOffNotice.keepOnActionId) == "downloads.cancel")
        #expect(TurnOffNotice.engineMethod(actionIdentifier: "default") == nil)
        #expect(TurnOffNotice.engineMethod(actionIdentifier: "something else") == nil)
    }
}
