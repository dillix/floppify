import Foundation
import Testing
@testable import FloppifyCore

@Suite struct JunkProtectedNameTests {
    private static let names = ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"]

    @Test(arguments: names)
    func rootSystemFileWithJunkLongNameIsKept(name: String) throws {
        var builder = Fat12Builder()
        builder.addFile(name, long: ".DS_Store", attributes: 0x22)
        var image = builder.data
        let report = try JunkCleaner.clean(&image)
        #expect(report.removed == [])
        #expect(report.skipped == [JunkSkip(path: ".DS_Store", reason: .systemFileName)])
        #expect(image == builder.data)
    }

    @Test(arguments: names)
    func protectionIsForTheRootOnly(name: String) throws {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("DIR")
        builder.addFile(name, long: ".DS_Store", attributes: 0x22, to: directory)
        var image = builder.data
        let report = try JunkCleaner.clean(&image)
        #expect(report.removed == ["DIR/.DS_Store"])
        #expect(report.skipped == [])
        #expect(try volume(image).problems == [])
    }
}
