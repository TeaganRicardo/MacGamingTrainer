import Foundation

func require(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    if try !condition() { fatalError("Bootstrap pipe mismatch at line \(line)") }
}

@main
enum BootstrapPipeMain {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments.count == 3 {
            try scriptedChild(root, mode: CommandLine.arguments[2])
            return
        }
        let target = BackendTarget(lifetime: ProcessLifetime(pid: 42, identity: "fixture-owner"),
                                   executable: TrainerTargetExecutable("/fixture"))
        try checkRuntimeLifecycle(root)
        try checkChildPipes(root, target: target)
        print("native_bootstrap_pipe_contract_ok")
    }
}
