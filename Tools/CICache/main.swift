import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment
do {
    guard let mode = args.first else { throw CacheError("Expected toolchain, shared-tests or cache") }
    switch (mode, args.count) {
    case ("toolchain", 1): print(try cacheJSON(Cache.toolchain(env)))
    case ("shared-tests", 1): print(try Cache.sharedTests())
    case ("cache", 3):
        let scopes: [String] = try checked(json(args[2]), "Expected scope array")
        for line in try Cache.digest(args[1], scopes) { print(line) }
    default: throw CacheError("Unexpected CI cache arguments")
    }
} catch {
    FileHandle.standardError.write(Data(("CI cache: \(error)\n").utf8))
    exit(2)
}
