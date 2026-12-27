import Testing
@testable import Terrarium

@Suite struct SizeChoicesTests {
    @Test func neverMoreThanTheMacHas() {
        #expect(SizeChoices.cpus(current: 4, host: 12) == [1, 2, 3, 4, 6, 8, 10, 12])
        #expect(SizeChoices.cpus(current: 4, host: 11).last == 11)
        #expect(SizeChoices.cpus(current: 2, host: 2) == [1, 2])
        #expect(SizeChoices.memoryGiB(current: 4, host: 22) == [1, 2, 4, 6, 8, 12, 16, 20])
        #expect(SizeChoices.diskGiB(current: 64, drive: 30) == [8, 12, 16, 20, 24, 28, 64])
    }

    /// A picker without its current value shows a blank.
    @Test func currentValueIsAlwaysOffered() {
        #expect(SizeChoices.cpus(current: 16, host: 8).contains(16))
        #expect(SizeChoices.memoryGiB(current: 5, host: 22) == [1, 2, 4, 5, 6, 8, 12, 16, 20])
    }

    @Test func disksOnlyGrow() {
        #expect(SizeChoices.diskGiB(current: 70, from: 70, drive: 85) == [70, 72, 76, 80, 84])
        #expect(SizeChoices.diskGiB(current: 80, from: 70, drive: 85).first == 70, "back to where it started")
        #expect(SizeChoices.diskGiB(current: 500, from: 500, drive: 460) == [500], "bigger than this Mac's drive")
    }

    @Test func diskStepsGrowWithTheSize() {
        let sizes = SizeChoices.diskGiB(current: 8, drive: 2048)
        #expect([20, 64, 80, 100, 200, 256, 400, 512, 1024].allSatisfy(sizes.contains))
        #expect(!sizes.contains(132) && sizes.contains(136) && sizes.contains(272) && !sizes.contains(264))
        #expect(sizes.last == 2048 && sizes.count == 95)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func typedSizesStayInRange() {
        #expect(SizeField.size("21", in: 8...460) == 21)
        #expect(SizeField.size("20 GB", in: 8...460) == 20)
        #expect(SizeField.size("2", in: 8...460) == 8)
        #expect(SizeField.size("99999999999999999999", in: 8...460) == 460)
        #expect(SizeField.size("", in: 8...460) == nil)
    }

    @Test func arrowKeysStepThroughChoices() {
        #expect(SizeSlider.neighbor(of: 16, up: true, in: [8, 16, 24]) == 24)
        #expect(SizeSlider.neighbor(of: 21, up: false, in: [8, 16, 24]) == 16, "typed in between")
        #expect(SizeSlider.neighbor(of: 24, up: true, in: [8, 16, 24]) == 24)
        #expect(SizeSlider.neighbor(of: 8, up: false, in: [8, 16, 24]) == 8)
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
