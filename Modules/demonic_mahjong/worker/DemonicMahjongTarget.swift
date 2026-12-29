import Foundation
#if canImport(Darwin)
import Darwin
import MachO
#endif

/// A recorded build is development evidence, not a native session or permission
/// to enable gameplay. Discovery never starts the game or installs a helper.
final class DemonicMahjongTarget {
    enum Status: String { case absent, unknown, unsupported, incompatible, verified }
    private let probe: BackendTargetProbe
    let launcher: WorkerSteamLaunch
    let version: String
    private let uuid: UUID
    private let hashes: [String: String]

    #if canImport(Darwin)
    private struct Proof {
        let owner: ProcessLifetime
        let executable: ExecutableUUIDProof
        let files: [URL: RegularFileIdentity]
    }
    // Only a positively verified different lifetime may replace this proof.
    // An observation refusal/temporary absence cannot attest new files for a
    // process that might still own the old mapped image.
    private var verified: Proof?
    #endif

    init(manifestURL: URL) throws {
        let manifest = try BackendFiles.moduleManifest(at: manifestURL)
        guard let target = manifest["targetApplication"] as? [String: Any],
              let build = manifest["supportedBuild"] as? [String: Any],
              build["architecture"] as? String == "arm64",
              let version = build["buildVersion"] as? String,
              let uuid = (build["uuid"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw BackendTargetError.invalidManifest
        }
        let resource = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("demonic_mahjong.installed_source_hashes.json")
        let evidence = try BackendFiles.json(Data(contentsOf: resource))
        guard let files = evidence["files"] as? [String: String], !files.isEmpty else {
            throw BackendTargetError.invalidManifest
        }
        probe = try BackendTargetProbe(targetApplication: target)
        launcher = WorkerSteamLaunch(manifest: manifest, probe: probe)
        self.version = version
        self.uuid = uuid
        hashes = files
    }

    #if canImport(Darwin)
    private enum BuildFailure: Error { case unsupported, incompatible }

    private func verify(_ target: BackendTarget) throws {
        var cpu = proc_archinfo()
        let size = Int32(MemoryLayout.size(ofValue: cpu))
        guard proc_pidinfo(target.lifetime.pid, PROC_PIDARCHINFO, 0, &cpu, size) == size,
              cpu.p_cputype == CPU_TYPE_ARM64 else { throw BuildFailure.unsupported }

        let executable = target.executable.url
        if let verified, verified.owner.same(target.lifetime) {
            guard verified.executable.isCurrent(at: executable),
                  verified.files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else {
                throw BuildFailure.incompatible
            }
            return
        }
        guard let proof = ExecutableUUIDProof.read(executable, cpu: CPU_TYPE_ARM64),
              proof.uuid == uuid, let bundle = target.executable.bundle else { throw BuildFailure.incompatible }
        let contents = bundle.appendingPathComponent("Contents")
        var files: [URL: RegularFileIdentity] = [:]
        for (path, hash) in hashes {
            let file = contents.appendingPathComponent(path)
            guard let identity = RegularFileIdentity.at(file),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  saveHash(data) == hash,
                  RegularFileIdentity.at(file) == identity else { throw BuildFailure.incompatible }
            files[file] = identity
        }
        guard proof.isCurrent(at: executable),
              files.allSatisfy({ RegularFileIdentity.at($0.key) == $0.value }) else { throw BuildFailure.incompatible }
        verified = Proof(owner: target.lifetime, executable: proof, files: files)
    }
    #endif

    func status() -> Status {
        #if canImport(Darwin)
        do {
            if try probe.locate(verifyBuild: verify) != nil { return .verified }
            return .absent
        } catch BuildFailure.unsupported {
            return .unsupported
        } catch BuildFailure.incompatible {
            return .incompatible
        } catch {
            return .unknown
        }
        #else
        return .unknown
        #endif
    }
}
