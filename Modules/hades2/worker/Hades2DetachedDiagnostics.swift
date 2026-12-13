import Foundation

/// Observation only. A previously seen PID is not evidence of a current session.
extension Hades2DetachedScan {
    func diagnostics(installation: Hades2Installation, service: CoreSaveService) -> WorkerReply {
        let identity = WorkerConfiguration.identity
        let unavailable = "hades2.diagnostics.detail.unavailable"
        var checks = [[String: Any]]()
        func add(_ id: String, _ detail: String, ok: Bool = false, status: String? = nil,
                 name: String? = nil, labels: [String] = [], arguments: [String] = []) {
            var row: [String: Any] = ["id": id, "name": "hades2.diagnostics.check." + (name ?? id),
                                      "ok": status.map { $0 == "passed" } ?? ok, "detail": detail]
            row["status"] = status
            if !labels.isEmpty { row["nameArguments"] = labels }
            if !arguments.isEmpty { row["detailArguments"] = arguments }
            checks.append(row)
        }
        add("runtimeRefresh", "hades2.diagnostics.detail.residentDisconnected", status: "unknown")
        add("protocolVersion", "hades2.diagnostics.detail.protocolVersion", ok: true, arguments: [
            String(identity.hostProtocolVersion), String(identity.moduleProtocolVersion), WorkerConfiguration.backendVersion,
        ])
        add("backendProcess", CommandLine.arguments[0], ok: true)
        add("nativeRuntime", "Swift · " + ProcessInfo.processInfo.operatingSystemVersionString, ok: true)
        let install = diagnosticInstall(installation)
        let directory = install?.bundle.resolvingSymlinksInPath()
        add("install", install?.bundle.path ?? unavailable,
            ok: (try? directory?.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
            status: install == nil ? "unknown" : nil, labels: [WorkerConfiguration.displayName])
        add("symbols", symbols?.path ?? unavailable,
            ok: (try? symbols?.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            status: symbols == nil ? "unknown" : nil)
        let roots = service.spec.roots.map { service.roots[$0.id]! }
        let present = roots.allSatisfy { url in
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink == false
        }
        add("saves", roots.map(\.path).joined(separator: " · "), ok: present, status: roots.isEmpty ? "unknown" : nil)

        if let install {
            do {
                let build = try inspect(install)
                let steam = build.build ?? "—"
                if build.verified {
                    add("gameBuild", "\(build.version) · Steam \(steam)", status: "passed")
                } else {
                    add("gameBuild", "hades2.error.unverifiedBuildWarning", status: "warning",
                        arguments: [build.diagnosticVersion, steam, build.uuid])
                }
            } catch let error as WorkerFailure {
                add("gameBuild", error.presentation, status: "warning", arguments: error.presentationArguments)
            } catch {
                add("gameBuild", error.localizedDescription, status: "warning")
            }
            let text: Hades2InstalledText
            if case let .selected(bundle, index) = installation, bundle == directory {
                text = index
            } else {
                text = Hades2InstalledText(game: install.bundle)
            }
            if let name = text.locationName("WeaponUpgrade", "zh-CN"), !name.isEmpty {
                add("officialText", name, status: "passed")
            } else {
                add("officialText", "hades2.diagnostics.detail.missingWeaponUpgrade", status: "warning")
            }
        } else {
            for id in ["gameBuild", "officialText"] { add(id, unavailable, status: "unknown") }
        }
        add("lldb", unavailable, status: "unknown")
        add("nativeDebugger", unavailable, status: "unknown")
        add("process", pid == nil ? unavailable : "hades2.diagnostics.detail.unavailableLastPid",
            status: "unknown", labels: [WorkerConfiguration.displayName], arguments: pid.map { [String($0)] } ?? [])
        for id in ["luaConnection", "luaRevision", "heroObjectId", "runCount", "currentScene"] {
            add(id, unavailable, status: "unknown")
        }
        for id in Hades2Preferences.toggles + ["damageMultiplier", "gameSpeed"] {
            let label = id == "gameSpeed" ? "hades2.gameSpeed.title" : "hades2.feature." +
                (id.hasSuffix("Enabled") ? String(id.dropLast("Enabled".count)) : id)
            add("featureSupport." + id, unavailable, status: "unknown", name: "featureSupport", labels: [label])
        }
        for id in ["dodge", "crit", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
                   "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost",
                   "enemyProjectileSpeed", "manaRegen", "enemyDamage", "enemyHealth"] {
            add("statSupport." + id, unavailable, status: "unknown", name: "statSupport", labels: ["hades2.stat." + id])
        }
        for id in ["castRuntime", "hexRuntime"] { add(id, unavailable, status: "unknown") }
        return WorkerReply([
            "checks": checks, "passed": checks.filter { $0["ok"] as? Bool == true }.count, "total": checks.count,
            "protocolVersion": identity.hostProtocolVersion, "moduleProtocolVersion": identity.moduleProtocolVersion,
            "backendVersion": WorkerConfiguration.backendVersion, "state": [String: Any](),
        ], target: ["kind": "observation"])
    }
}
