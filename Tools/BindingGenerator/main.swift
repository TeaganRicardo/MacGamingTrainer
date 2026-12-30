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
            try BuildManifest.validate(Array(args.dropFirst(3)), root: root)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(2)
        }
        exit(0)
    }
    guard args.count >= 5 else { throw GenerationError("Usage: BindingGenerator root destination target-name target-path") }
    guard args[3] != "TrainerApp" else { throw GenerationError("A standalone pack has no bundled App frontend.") }
    guard args.count == 5 || args[5] == "--localization-inputs" else {
        throw GenerationError("Unexpected arguments for Worker binding generation.")
    }
    let root = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath(), output = URL(fileURLWithPath: args[2])
    let target = URL(fileURLWithPath: args[4]).resolvingSymlinksInPath()
    let inputs = args.count == 5 ? nil : Array(args.dropFirst(6))
    let sources = try generate(root: root, target: target, localizationInputs: inputs)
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
