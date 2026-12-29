# mgt-test: both
"""Exercise shared LuaLiteral encoding and Lua 5.2 round-trip semantics."""

from pathlib import Path
import os
import subprocess
from tempfile import TemporaryDirectory

from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[1]

HARNESS = r'''
import CoreFoundation
import Foundation

private func check(_ condition: @autoclosure () throws -> Bool, _ message: String, line: UInt = #line) rethrows {
    if try !condition() {
        FileHandle.standardError.write(Data("LuaLiteral check failed at line \(line): \(message)\n".utf8))
        exit(1)
    }
}

private func expectMalformed(_ value: Any, _ label: String, line: UInt = #line) {
    do {
        _ = try LuaLiteral.encode(value)
        check(false, "expected malformed error for \(label)", line: line)
    } catch BackendStorageError.malformed {}
    catch {
        check(false, "unexpected error for \(label): \(error)", line: line)
    }
}

private func verifyAll(_ luaPath: String) throws {
    // 1. Exact string escaping: quotes, backslashes, all control bytes, DEL, and UTF-8.
    check(LuaLiteral.string("") == "\"\"", "empty string")
    check(LuaLiteral.string("abc_123 !@#") == "\"abc_123 !@#\"", "printable ASCII stays unescaped")
    check(LuaLiteral.string("a\"b\\c") == "\"a\\x22b\\x5cc\"", "quotes and backslashes")
    check(LuaLiteral.string("\u{00}\t\n\r\u{1f}\u{7f}") == "\"\\x00\\x09\\x0a\\x0d\\x1f\\x7f\"", "control bytes and DEL")
    check(LuaLiteral.string("\u{01}abc\u{01}0") == "\"\\x01abc\\x010\"", "hex escapes do not consume adjacent digits")
    check(LuaLiteral.string("café 试验🌙") == "\"café 试验🌙\"", "UTF-8 preserves raw multibyte bytes")

    // 2. Foundation Bool vs NSNumber distinction (especially 1/0 vs true/false).
    try check(LuaLiteral.encode(NSNull()) == "nil", "NSNull")
    try check(LuaLiteral.encode(true) == "true", "Swift true")
    try check(LuaLiteral.encode(false) == "false", "Swift false")
    try check(LuaLiteral.encode(NSNumber(value: true)) == "true", "NSNumber true")
    try check(LuaLiteral.encode(NSNumber(value: false)) == "false", "NSNumber false")
    try check(LuaLiteral.encode(kCFBooleanTrue!) == "true", "CFBoolean true")
    try check(LuaLiteral.encode(kCFBooleanFalse!) == "false", "CFBoolean false")
    try check(LuaLiteral.encode(NSNumber(value: 1)) == "1", "NSNumber(1) must not become true")
    try check(LuaLiteral.encode(NSNumber(value: 0)) == "0", "NSNumber(0) must not become false")

    // 3. Integers and floating-point numbers.
    try check(LuaLiteral.encode(0) == "0", "zero")
    try check(LuaLiteral.encode(-42) == "-42", "negative int")
    try check(LuaLiteral.encode(Int64.min) == "-9223372036854775808", "Int64.min")
    try check(LuaLiteral.encode(Int64.max) == "9223372036854775807", "Int64.max")
    try check(LuaLiteral.encode(UInt64.max) == "18446744073709551615", "UInt64.max")
    try check(LuaLiteral.encode(Float(0.1)) == "0.1", "Float(0.1)")
    try check(LuaLiteral.encode(Double(1.5)) == "1.5", "Double(1.5)")
    try check(LuaLiteral.encode(Double(-0.0)) == "-0.0", "negative zero")
    try check(LuaLiteral.encode(Double(1.0000000000000002)) == "1.0000000000000002", "shortest double round-trip")

    // 4. JSONSerialization decoded values preserve Bool vs Int vs Double vs NSNull.
    let json = #"{"bools":[true,false],"nums":[0,1,1.5],"null":null,"text":"line1\nline2"}"#
    let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8))
    let encodedJSON = try LuaLiteral.encode(decoded)
    check(
        encodedJSON == #"{"#
            + #"["bools"]={true,false},"#
            + #"["null"]=nil,"#
            + #"["nums"]={0,1,1.5},"#
            + #"["text"]="line1\x0aline2""#
            + #"}"#,
        "JSONSerialization round-trip encoding: \(encodedJSON)"
    )

    // 5. Non-finite and unsupported types reject with BackendStorageError.malformed.
    for bad: Any in [
        Double.nan, Double.infinity, -Double.infinity,
        Float.nan, Float.infinity, -Float.infinity,
        NSNumber(value: Double.nan), NSNumber(value: Double.infinity),
        [1, Double.nan] as [Any],
        ["ok": 1, "bad": Double.infinity] as [String: Any],
        Date(),
        [1: "non-string-key"] as [Int: String],
    ] {
        expectMalformed(bad, "\(bad)")
    }

    // 6. Arrays and deterministically sorted dictionary keys.
    try check(LuaLiteral.encode([Any]()) == "{}", "empty array")
    try check(LuaLiteral.encode([String: Any]()) == "{}", "empty dictionary")
    let nested: [String: Any] = [
        "z": [1, true, "q\"w", NSNull()] as [Any],
        "a": ["inner": "试验🌙", "flag": false] as [String: Any],
        "b\nc": 2.25,
    ]
    let nestedLua = try LuaLiteral.encode(nested)
    check(
        nestedLua == #"{["a"]={["flag"]=false,["inner"]="试验🌙"},["b\x0ac"]=2.25,["z"]={1,true,"q\x22w",nil}}"#,
        "sorted nested dictionary: \(nestedLua)"
    )

    // 7. Execute generated expressions in real Lua 5.2 and verify exact decoded values.
    var allControl = ""
    for byte in UInt8(0)...UInt8(31) {
        allControl.unicodeScalars.append(UnicodeScalar(byte))
    }
    allControl.unicodeScalars.append(UnicodeScalar(0x7f))
    let controlLiteral = LuaLiteral.string(allControl)
    let utf8Literal = LuaLiteral.string("e\u{301} café 试验🌙 \"\\ \u{01}0 \u{01}a")
    let luaScript = """
    local ctl = assert(load("return " .. \(LuaLiteral.string(controlLiteral))))()
    assert(#ctl == 33, "control byte length: " .. #ctl)
    for i = 1, 32 do
      assert(string.byte(ctl, i) == i - 1, "byte mismatch at " .. i)
    end
    assert(string.byte(ctl, 33) == 127, "DEL mismatch")

    local txt = assert(load("return " .. \(LuaLiteral.string(utf8Literal))))()
    local expected_bytes = { \(Array("e\u{301} café 试验🌙 \"\\ \u{01}0 \u{01}a".utf8).map(String.init).joined(separator: ",")) }
    assert(#txt == #expected_bytes, "utf8 byte length mismatch")
    for i = 1, #expected_bytes do
      assert(string.byte(txt, i) == expected_bytes[i], "utf8 byte mismatch at " .. i)
    end

    local tbl = \(nestedLua)
    assert(tbl["a"]["flag"] == false)
    assert(tbl["a"]["inner"] == "试验🌙")
    assert(tbl["b\\nc"] == 2.25)
    assert(tbl["z"][1] == 1 and tbl["z"][2] == true and tbl["z"][3] == 'q"w' and tbl["z"][4] == nil)

    local j = \(encodedJSON)
    assert(j.bools[1] == true and j.bools[2] == false)
    assert(j.nums[1] == 0 and j.nums[2] == 1 and j.nums[3] == 1.5)
    assert(j["null"] == nil)
    assert(j.text == "line1\\nline2")
    print("lua_literal_lua52_ok")
    """

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: luaPath)
    proc.arguments = ["-"]
    let input = Pipe()
    let output = Pipe()
    proc.standardInput = input
    proc.standardOutput = output
    try proc.run()
    try input.fileHandleForWriting.write(contentsOf: Data(luaScript.utf8))
    try input.fileHandleForWriting.close()
    let stdoutData = output.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let stdout = String(decoding: stdoutData, as: UTF8.self)
    check(proc.terminationStatus == 0 && stdout.contains("lua_literal_lua52_ok"), "lua5.2 evaluation failed: \(stdout)")
}

try verifyAll(CommandLine.arguments[1])
print("lua_literal_ok")
'''


def run() -> None:
    lua = require_lua52("LuaLiteral unit tests")
    with TemporaryDirectory(prefix="mgt-lua-literal-") as directory:
        work = Path(directory)
        main_swift = work / "main.swift"
        main_swift.write_text(HARNESS, encoding="utf-8")
        binary = work / "lua_literal_test"
        swiftc = os.environ.get("SWIFTC", "swiftc")
        subprocess.run([
            swiftc, "-swift-version", "6", "-package-name", "MacGamingTrainer",
            "-module-cache-path", work / "modules", "-o", binary,
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Backend/Mailbox/LuaLiteral.swift",
            main_swift,
        ], check=True, timeout=120)
        subprocess.run([binary, lua], check=True, timeout=15)


if __name__ == "__main__":
    run()
