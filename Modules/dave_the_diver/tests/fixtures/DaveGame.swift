import Darwin
import Foundation

// A cooperative main-thread driver in this test executable. Use the same
// compiled ARM64 mailbox as production, with a fixture-only build identity.
@MainActor
func serveDaveFixture() -> (Int32) -> Int32 {
    let directory = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
    let helper = directory.appendingPathComponent("native/libMGTCommandMailbox.dylib")
    let library = dlopen(helper.path, RTLD_NOW | RTLD_LOCAL)!
    typealias Start = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<CChar>, Int) -> Int32
    typealias Step = @convention(c) (Int32) -> Int32
    let start = unsafeBitCast(dlsym(library, "fixtureStart")!, to: Start.self)
    let step = unsafeBitCast(dlsym(library, "fixtureStep")!, to: Step.self)
    let base = ProcessInfo.processInfo.environment["MGT_MAILBOX_RENDEZVOUS_DIR"]!
    let path = "\(base)/mgt-r-dave-\(getpid()).sock"
    var diagnostic = [CChar](repeating: 0, count: 512)
    let status = start(path, &diagnostic, 512)
    precondition(status == 0, String(cString: diagnostic))
    _ = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in _ = step(0) }
    return step
}
