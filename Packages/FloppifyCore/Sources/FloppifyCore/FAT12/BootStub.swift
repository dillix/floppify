/// The boot code of a blank Floppify disk: it prints that this is not a system
/// disk, waits for a key and asks the BIOS to boot again. Written for Floppify.
enum BootStub {
    /// Jump over the BIOS parameter block: `jmp short 0x3E; nop`.
    static let jump: [UInt8] = [0xEB, 0x3C, 0x90]
    /// Offset of the code in the boot sector; it runs at 0x7C3E.
    static let codeOffset = 0x3E
    /// Offset of the 0x55AA signature, where the code area ends.
    static let signatureOffset = 510

    private static let instructions: [UInt8] = [
        0xFA,             // 00      cli              no interrupts while the stack moves
        0x31, 0xC0,       // 01      xor ax, ax
        0x8E, 0xD0,       // 03      mov ss, ax
        0xBC, 0x00, 0x7C, // 05      mov sp, 0x7C00   stack below this sector
        0xFB,             // 08      sti
        0x8E, 0xD8,       // 09      mov ds, ax       so the message address is absolute
        0xFC,             // 0B      cld              lodsb moves forward
        0xBE, 0x63, 0x7C, // 0C      mov si, 0x7C63   the message, at 0x7C3E + 0x25
        0xAC,             // 0F next lodsb            al = [si], si += 1
        0x84, 0xC0,       // 10      test al, al
        0x74, 0x09,       // 12      jz done          (+9 to 0x1D)
        0xB4, 0x0E,       // 14      mov ah, 0x0E     BIOS teletype output
        0xBB, 0x07, 0x00, // 16      mov bx, 0x0007   page 0, light grey
        0xCD, 0x10,       // 19      int 0x10
        0xEB, 0xF2,       // 1B      jmp next         (-14 to 0x0F)
        0x31, 0xC0,       // 1D done xor ax, ax       ah = 0: wait for a key
        0xCD, 0x16,       // 1F      int 0x16
        0xCD, 0x19,       // 21      int 0x19         load a boot sector again
        0xEB, 0xFE,       // 23      jmp $            if the BIOS returns
    ]                     // 25      message follows

    private static let message = "\r\nNot a system disk. Replace it and press a key.\r\n"

    /// Everything from `codeOffset` to the signature, zero-padded.
    static let codeArea: [UInt8] = {
        let used = instructions + Array(message.utf8) + [0]
        return used + [UInt8](repeating: 0, count: signatureOffset - codeOffset - used.count)
    }()

    /// True if the boot sector in `bytes` carries exactly this code.
    static func matches(_ bytes: [UInt8]) -> Bool {
        bytes.prefix(jump.count).elementsEqual(jump)
            && bytes[codeOffset ..< signatureOffset].elementsEqual(codeArea)
    }
}
