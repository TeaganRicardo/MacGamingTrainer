import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
do {
    guard let mode = args.first else { throw EvidenceError("Expected toolchain, cache, checkout, scope, or job") }
    switch (mode, args.count) {
    case ("toolchain", 1): print(try receiptJSON(Cache.toolchain(env)))
    case ("cache", 3):
        let scopes: [String] = try checked(json(args[2]), "Expected scope array")
        for line in try Cache.digest(args[1], scopes) { print(line) }
    case ("checkout", 1): print(try Receipt.checkout())
    case ("scope", 7): try Receipt.scope(args[1], args[2], args[3], args[4], args[5], args[6])
    case ("job", 4): try Receipt.job(args[1], args[2], args[3], env)
    default: throw EvidenceError("Unexpected CI evidence arguments")
    }
} catch {
    let message = ["checkout", "scope", "job"].contains(args.first ?? "")
        ? "CI test receipt unavailable: incomplete or inconsistent evidence" : "CI evidence: \(error)"
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}
