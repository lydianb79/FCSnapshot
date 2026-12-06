import Testing
@testable import FCKit

@Suite("STM32G473/G474 recognition")
struct G4LayoutTests {
    @Test func layoutIdentifiesG47x() throws {
        let regions = try DfuMemoryLayout.parse("@Internal Flash   /0x08000000/256*02Kg")
        let region = try #require(DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: nil))
        let inferred = try #require(SupportMatrix.shared.inferFamily(bootloader: USBID(0x0483, 0xdf11), region: region))
        #expect(inferred.family.id == "stm32g4")
        #expect(inferred.mcu == "STM32G473/G474")
    }
}
