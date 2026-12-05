// Prints the hardware support matrix as a Markdown table, for the README.
// Usage: swift run --package-path Packages/FCKit matrix-doc
import FCKit

let matrix = SupportMatrix.shared
print("| Family | Firmware | Boards | Bootloader | USB ID (bootloader) | USB ID (firmware) | Software entry | Flash | Readback | Backend | Notes |")
print("|---|---|---|---|---|---|---|---|---|---|---|")
for f in matrix.families {
    let firmware = f.firmwareSupport.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "<br>")
    let entry = f.bootloader.softwareEntry ? "yes" : "**no** (BOOT button)"
    let notes = f.notes.replacingOccurrences(of: "|", with: "\\|")
    print("| \(f.name) | \(firmware) | \(f.boardCount) | \(f.bootloader.name) | \(f.bootloader.usbIDs.map { "`\($0)`" }.joined(separator: " ")) | \(f.normalUSBIDs.map { "`\($0)`" }.joined(separator: " ")) | \(entry) | \(f.flashLocation.rawValue) | \(f.readback.rawValue) | \(f.backend.rawValue) | \(notes) |")
}
print("")
for spec in matrix.firmware {
    print("- **\(spec.variant.displayName)**: CLI `\(spec.cliBootloaderCommand)`, MSP_REBOOT (68) payload \(spec.mspRebootRom) from version \(spec.mspRebootMinimumMajorVersion). \(spec.notes)")
}
