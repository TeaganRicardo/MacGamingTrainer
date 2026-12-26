import Foundation

/// Keys are physical entries, never dictionary keys. Preserve duplicate keys, non-UTF8
/// text, numeric bit patterns (including NaN payloads), and the array/hash boundary.
enum HadesLuaValue {
    typealias Entry = (key: HadesLuaValue, value: HadesLuaValue)
    case none, boolean(Bool), number(bits: UInt64), string(Data)
    case table(arrayCount: Int, entries: [Entry])
}
