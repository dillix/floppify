import Testing
@testable import FloppifyCore

@Suite struct FloppyFormatTests {
    @Test func detectsSupportedSizes() {
        #expect(FloppyFormat(byteCount: 737_280) == .dd720)
        #expect(FloppyFormat(byteCount: 1_474_560) == .hd1440)
    }

    @Test(arguments: [0, -1, 512, 368_640, 737_279, 737_281, 1_228_800, 1_474_048, 1_475_072, 1_720_320, 2_949_120])
    func rejectsOtherSizes(size: Int) {
        #expect(FloppyFormat(byteCount: size) == nil)
    }

    @Test func geometry() {
        #expect(FloppyFormat.dd720.sectorsPerTrack == 9)
        #expect(FloppyFormat.hd1440.sectorsPerTrack == 18)
        for format in FloppyFormat.allCases {
            #expect(format.cylinders == 80)
            #expect(format.heads == 2)
            #expect(format.trackCount == 160)
            #expect(format.byteCount == format.sectorCount * 512)
        }
    }

    @Test(arguments: FloppyFormat.allCases)
    func tracksCoverEverySectorInOrder(format: FloppyFormat) {
        var next = 0
        for track in 0 ..< format.trackCount {
            let position = format.cylinderHead(ofTrack: track)
            #expect(format.track(cylinder: position.cylinder, head: position.head) == track)
            let sectors = format.sectors(inTrack: track)
            #expect(sectors.lowerBound == next)
            #expect(sectors.allSatisfy { format.track(containingLBA: $0) == track })
            next = sectors.upperBound
        }
        #expect(next == format.sectorCount)
    }
}
