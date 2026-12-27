import Testing
@testable import Terrarium

@Suite struct SizeChoicesTests {
    @Test func neverMoreThanTheMacHas() {
        #expect(SizeChoices.cpus(current: 4, host: 12) == [1, 2, 3, 4, 6, 8, 10, 12])
        #expect(SizeChoices.cpus(current: 4, host: 11).last == 11)
        #expect(SizeChoices.cpus(current: 2, host: 2) == [1, 2])
        #expect(SizeChoices.memoryGiB(current: 4, host: 22) == [1, 2, 4, 6, 8, 12, 16, 20])
        #expect(SizeChoices.diskGiB(current: 64, drive: 100) == [8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 88, 96])
    }

    /// A picker without its current value shows a blank.
    @Test func currentValueIsAlwaysOffered() {
        #expect(SizeChoices.cpus(current: 16, host: 8).contains(16))
        #expect(SizeChoices.memoryGiB(current: 5, host: 22) == [1, 2, 4, 5, 6, 8, 12, 16, 20])
    }

    @Test func disksOnlyGrow() {
        #expect(SizeChoices.diskGiB(current: 70, from: 70, drive: 100) == [70, 72, 80, 88, 96])
        #expect(SizeChoices.diskGiB(current: 500, from: 500, drive: 460) == [500], "bigger than this Mac's drive")
    }

    @Test func diskStepsGrowWithTheSize() {
        let sizes = SizeChoices.diskGiB(current: 8, drive: 2048)
        #expect(sizes.contains(136) == false && sizes.contains(144) && sizes.contains(288) && sizes.contains(576))
        #expect(sizes.last == 2048 && sizes.count == 48)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func sliderStopsAtChoices() {
        #expect(SizeSlider.choice(at: 1.4, in: [8, 16, 24]) == 16)
        #expect(SizeSlider.choice(at: 9, in: [8, 16, 24]) == 24)
        #expect(SizeSlider.choice(at: 1, in: [500]) == 500)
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
