import Testing
@testable import Terrarium

@Suite struct SizeChoicesTests {
    @Test func neverMoreThanTheMacHas() {
        #expect(SizeChoices.cpus(current: 4, host: 12) == [1, 2, 3, 4, 6, 8, 10, 12])
        #expect(SizeChoices.cpus(current: 4, host: 11).last == 11)
        #expect(SizeChoices.cpus(current: 2, host: 2) == [1, 2])
        #expect(SizeChoices.memoryGiB(current: 4, host: 22) == [1, 2, 4, 6, 8, 12, 16, 20])
        #expect(SizeChoices.diskGiB(current: 64, drive: 460) == [8, 16, 32, 64, 80, 128, 256])
    }

    /// A picker without its current value shows a blank.
    @Test func currentValueIsAlwaysOffered() {
        #expect(SizeChoices.cpus(current: 16, host: 8).contains(16))
        #expect(SizeChoices.memoryGiB(current: 5, host: 22) == [1, 2, 4, 5, 6, 8, 12, 16, 20])
    }

    @Test func disksOnlyGrow() {
        #expect(SizeChoices.diskGiB(current: 72, from: 72, drive: 460) == [72, 80, 128, 256])
    }

    @Test func labels() {
        #expect(SizeChoices.label(512) == "512 GB")
        #expect(SizeChoices.label(2048) == "2 TB")
    }

    @Test @MainActor func defaultsFitThisMac() {
        let m = NewMachineModel()
        #expect(m.cpus <= SizeChoices.hostCPUs)
        #expect(m.memoryGiB <= SizeChoices.hostMemoryGiB)
    }
}
