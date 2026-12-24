import Foundation

do {
    let args = CommandLine.arguments
    if args.count >= 3, args[1] == "--command-contract" {
        do {
            let root = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
            try NumericGate.run(root: root, arguments: Array(args.dropFirst(3)))
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
        exit(0)
    }
    if args.count >= 3, args[1] == "--validate-source" {
        do {
            let root = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
            try BuildManifest.validate(Array(args.dropFirst(3)), root: root) { declaration, manifest in
                _ = try commands(declaration.deletingLastPathComponent().appendingPathComponent("commands.json"), manifest: manifest)
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
        exit(0)
    }
    if args.count >= 4, args[1] == "--fixture-layout" {
        try FixtureLayout.run(root: URL(fileURLWithPath: args[2]), destination: args[3], ids: Array(args.dropFirst(4)))
        exit(0)
    }
    guard args.count >= 5 else { throw GenerationError("Usage: BindingGenerator root destination target-name target-path [game ... | --scripted-fixture-peer]") }
    let root = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath(), output = URL(fileURLWithPath: args[2])
    let target = URL(fileURLWithPath: args[4]).resolvingSymlinksInPath()
    let sources: [String: Data]
    if args[3] == "--command-fixture" {
        let manifest = try object(target.appendingPathComponent("module.json"))
        let (name, contract) = try commands(target.appendingPathComponent("commands.json"), manifest: manifest)
        sources = ["SelectedCommand.swift": Data((contract + "\ntypealias SelectedWorkerCommand = \(name)\n").utf8)]
    } else {
        let inputs = Array(args.dropFirst(5))
        let scriptedFixturePeer = inputs == ["--scripted-fixture-peer"]
        sources = try generate(root: root, name: args[3], target: target,
                               games: scriptedFixturePeer ? [] : inputs, scriptedFixturePeer: scriptedFixturePeer)
    }
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    for previous in try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil) where previous.pathExtension == "swift" && sources[previous.lastPathComponent] == nil { try fm.removeItem(at: previous) }
    for (filename, bytes) in sources {
        let path = output.appendingPathComponent(filename)
        if (try? Data(contentsOf: path)) != bytes { try bytes.write(to: path, options: .atomic) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1)
}
