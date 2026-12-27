import Foundation
import Testing
@testable import LoblollyEngine

/// The bytes here were produced by Postgres's own `*_send` functions and the
/// expected text by its casts, both on the Postgres 17 container, so each pair
/// is the server disagreeing or agreeing with this decoder.
@Suite("Binary cell text")
struct PostgresBinaryTextTests {

    private func text(_ oid: UInt32, _ hex: String) -> String {
        var bytes: [UInt8] = []
        var rest = Substring(hex)
        while let byte = UInt8(rest.prefix(2), radix: 16), !rest.isEmpty {
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        return PostgresBinaryText.text(type: oid, bytes: bytes)
    }

    @Test("Each value reads as the server prints it", arguments: [
        (UInt32(1700), "00000000c0000000", #"NaN"#),
        (UInt32(1700), "00000000d0000020", #"Infinity"#),
        (UInt32(1700), "00000000f0000020", #"-Infinity"#),
        (UInt32(1700), "000200000000000200011388", #"1.50"#),
        (UInt32(1700), "0000000000000000", #"0"#),
        (UInt32(1700), "0000000000000002", #"0.00"#),
        (UInt32(1700), "0002ffff40000006000c0bb8", #"-0.001230"#),
        (UInt32(1700), "00040002000000010001000000001388", #"100000000.5"#),
        (UInt32(1700), "00010001000000000001", #"10000"#),
        (UInt32(1700), "000e000c00000003000c0d801ed204d2162e23340d801ed204d2162e23340d801ed204ce", #"12345678901234567890123456789012345678901234567890.123"#),
        (UInt32(1082), "000023ad", #"2025-01-02"#),
        (UInt32(1082), "fff49d7b", #"0044-03-15 BC"#),
        (UInt32(1082), "00002279", #"2024-02-29"#),
        (UInt32(1082), "7fffffff", #"infinity"#),
        (UInt32(1082), "ffffffff", #"1999-12-31"#),
        (UInt32(1082), "fff4dbf9", #"0001-01-01"#),
        (UInt32(1114), "0002cdaf2f0b8bb0", #"2025-01-02 03:04:05.678"#),
        (UInt32(1114), "8000000000000000", #"-infinity"#),
        (UInt32(1114), "ffffffffffffffff", #"1999-12-31 23:59:59.999999"#),
        (UInt32(1114), "ff1af9e8fb46d000", #"0044-03-15 12:00:00 BC"#),
        (UInt32(1184), "0002cdaf2f013340", #"2025-01-02 03:04:05+00"#),
        (UInt32(1083), "00000008cd0e3a00", #"10:30:00"#),
        (UInt32(1083), "000000141dcfbee0", #"23:59:59.5"#),
        (UInt32(1186), "000000036c966ee0fffffffdfffffff6", #"-10 mons -3 days +04:05:06.7"#),
        (UInt32(1186), "fffffffe52d8b8000000000000000000", #"-02:00:00"#),
        (UInt32(1186), "00000000000000000000000100000000", #"1 day"#),
        (UInt32(1186), "00000000000000000000000000000000", #"00:00:00"#),
        (UInt32(1186), "0000000000000000000000000000000d", #"1 year 1 mon"#),
        (UInt32(1186), "7fffffffffffffff7fffffff7fffffff", #"infinity"#),
        (UInt32(1186), "00000001ad274800ffffffff00000000", #"-1 days +02:00:00"#),
        (UInt32(3802), "017b2261223a20317d", #"{"a": 1}"#),
        (UInt32(1007), "000000010000000000000017000000020000000100000004000000010000000400000002", #"{1,2}"#),
        (UInt32(1007), "00000002000000010000001700000002000000010000000200000001000000040000000100000004000000020000000400000003ffffffff", #"{{1,2},{3,NULL}}"#),
        (UInt32(1007), "000000000000000000000017", #"{}"#),
        (UInt32(1009), "00000001000000000000001900000005000000010000000361206200000000000000046e756c6c0000000371227100000005706c61696e", #"{"a b","","null","q\"q",plain}"#),
        (UInt32(1231), "0000000100000000000006a400000002000000010000000c0002000000000002000113880000000800000000c0000000", #"{1.50,NaN}"#),
        (UInt32(869), "022000040a000001", #"10.0.0.1"#),
        (UInt32(869), "020800040a000000", #"10.0.0.0/8"#),
        (UInt32(869), "0380001000000000000000000000000000000001", #"::1"#),
        (UInt32(650), "020801040a000000", #"10.0.0.0/8"#),
        (UInt32(26), "ffffffff", #"4294967295"#),
        (UInt32(20), "8000000000000000", #"-9223372036854775808"#),
        (UInt32(21), "fffb", #"-5"#),
        (UInt32(16), "01", #"t"#),
        (UInt32(701), "3ff8000000000000", #"1.5"#),
        (UInt32(701), "3ff0000000000000", #"1"#),
        (UInt32(701), "7ff8000000000000", #"NaN"#),
        (UInt32(701), "fff0000000000000", #"-Infinity"#),
        (UInt32(700), "3dcccccd", #"0.1"#),
        (UInt32(17), "00ff", #"\x00ff"#),
        (UInt32(2950), "a0eebc999c0b4ef8bb6d6bb9bd380a11", #"a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"#),
    ])
    func matchesServer(oid: UInt32, hex: String, expected: String) {
        #expect(text(oid, hex) == expected)
    }

    @Test("A type it does not know is named, never shown as bytes")
    func unknownType() {
        #expect(text(3904, "0200").hasPrefix("<type 3904"))
        // A truncated value is not guessed at either.
        #expect(text(1700, "0001").hasPrefix("<type 1700"))
    }
}
