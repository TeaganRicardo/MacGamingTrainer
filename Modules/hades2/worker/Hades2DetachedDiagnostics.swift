import CoreFoundation
import Foundation

/// Observation only. A previously seen PID is not evidence of a current session.
extension Hades2DetachedScan {
    func diagnostics(
        diagnosticReport: WorkerDiagnosticsReport, installation: Hades2Installation,
        service: CoreSaveService,
        liveRefresh: (() throws -> [String: Any])? = nil
    ) -> WorkerReply {
        let identity = diagnosticReport.identity
        let unavailable = "host.diagnostics.detail.unavailable"
        var checks = [[String: Any]]()
        func add(_ id: String, _ detail: String, ok: Bool = false, status: String? = nil,
                 name: String? = nil, labels: [String] = [], arguments: [String] = [], diagnostic: String? = nil) {
            var row: [String: Any] = ["id": id, "name": "hades2.diagnostics.check." + (name ?? id),
                                      "ok": status.map { $0 == "passed" } ?? ok, "detail": detail]
            row["status"] = status
            if !labels.isEmpty { row["nameArguments"] = labels }
            if !arguments.isEmpty { row["detailArguments"] = arguments }
            // The exported report keeps native error detail separately from player copy.
            row["diagnostic"] = diagnostic
            checks.append(row)
        }

        var liveState = [String: Any]()
        var liveAvailable = false
        if let liveRefresh {
            do {
                liveState = try liveRefresh()
                liveAvailable = true
                add("runtimeRefresh", "hades2.diagnostics.detail.liveRuntime", ok: true)
            } catch let failure as WorkerFailure {
                add("runtimeRefresh", "hades2.diagnostics.detail.runtimeRefreshFailed", ok: false,
                    diagnostic: failure.diagnostic ?? failure.presentation)
            } catch {
                add("runtimeRefresh", "hades2.diagnostics.detail.runtimeRefreshFailed", ok: false,
                    diagnostic: BackendDiagnostic.detail(for: error))
            }
        } else {
            add("runtimeRefresh", "hades2.diagnostics.detail.residentDisconnected", status: "unknown")
        }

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
        if let symbols {
            let available = (try? symbols.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            let detail = available ? "hades2.diagnostics.detail.compatibilityPresent" : "hades2.diagnostics.detail.compatibilityMissing"
            add("symbols", detail, ok: available, diagnostic: symbols.path)
        } else {
            add("symbols", unavailable, status: "unknown")
        }
        let roots = service.spec.roots.map { service.roots[$0.id]! }
        let present = roots.allSatisfy { (try? saveDirectory($0)) == true }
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
                add("gameBuild", BackendDiagnostic.detail(for: error), status: "warning")
            }
            // A diagnostic needs fresh names from all sources, not just the
            // description files watched by the shared Save text index.
            let text = Hades2InstalledText(game: install.bundle)
            if let name = text.locationName("WeaponUpgrade", "zh-CN"), !name.isEmpty {
                add("officialText", name, status: "passed")
            } else {
                add("officialText", "hades2.diagnostics.detail.missingWeaponUpgrade", status: "warning")
            }
        } else {
            for id in ["gameBuild", "officialText"] { add(id, unavailable, status: "unknown") }
        }

        let connected = liveAvailable && (liveState["connected"] as? NSNumber) === kCFBooleanTrue
        let livePID = connected ? BackendFiles.integer(liveState["pid"]) : nil
        if let livePID {
            add("process", String(livePID), status: "passed", labels: [WorkerConfiguration.displayName])
        } else {
            add("process", pid == nil ? unavailable : "hades2.diagnostics.detail.unavailableLastPid",
                status: "unknown", labels: [WorkerConfiguration.displayName], arguments: pid.map { [String($0)] } ?? [])
        }
        add("luaConnection", connected ? (liveState["status"] as? String ?? unavailable) : unavailable,
            status: connected ? "passed" : "unknown")

        let diag = (connected ? liveState["runtimeDiagnostics"] as? [String: Any] : nil) ?? [:]
        let scene = connected ? (liveState["scene"] as? String) : nil
        let observationFields: [(String, Any?)] = [
            ("luaRevision", diag["revision"]),
            ("heroObjectId", diag["heroObjectId"]),
            ("runCount", connected ? liveState["runCount"] : nil),
            ("currentScene", scene == "unknown" ? nil : scene),
        ]
        for (id, rawValue) in observationFields {
            if let value = rawValue, !(value is NSNull) {
                add(id, String(describing: value), status: "passed")
            } else {
                add(id, unavailable, status: "unknown")
            }
        }

        let featureSupport = (connected ? liveState["featureSupport"] as? [String: Any] : nil) ?? [:]
        let statSupport = (connected ? liveState["statSupport"] as? [String: Any] : nil) ?? [:]
        func addSupport(domain: String, key: String, raw: Any?, label: String) {
            let status: String
            let detail: String
            if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                status = num.boolValue ? "passed" : "warning"
                detail = num.boolValue ? "hades2.diagnostics.detail.supported" : "hades2.diagnostics.detail.unsupported"
            } else {
                status = "unknown"
                detail = unavailable
            }
            add("\(domain).\(key)", detail, status: status, name: domain, labels: [label])
            checks[checks.count - 1]["namePresentation"] = WorkerDiagnosticsReport.presentation(
                "hades2.diagnostics.check." + domain, [WorkerDiagnosticsReport.localized(label)])
            // The owner-proven applied speed is an observation, not a requested value.
            let errors = liveState["featureErrorPresentations"] as? [String: Any]
            if domain == "featureSupport", key == "gameSpeed", status == "passed", connected,
               errors?["gameSpeed"] == nil, liveState["preferenceApplyError"] as? String == nil,
               let number = diag["gameSpeedAppliedValue"] as? NSNumber,
               CFGetTypeID(number) != CFBooleanGetTypeID(), (0...10).contains(number.doubleValue) {
                checks[checks.count - 1]["detailPresentation"] = WorkerDiagnosticsReport.presentation(
                    "hades2.diagnostics.detail.speedApplied", [WorkerDiagnosticsReport.factor(number.doubleValue)])
            }
        }

        for id in Hades2Preferences.toggles + ["damageMultiplier", "gameSpeed"] {
            let label = id == "gameSpeed" ? "hades2.gameSpeed.title" : "hades2.feature." +
                (id.hasSuffix("Enabled") ? String(id.dropLast("Enabled".count)) : id)
            addSupport(domain: "featureSupport", key: id, raw: featureSupport[id], label: label)
        }
        for id in ["dodge", "crit", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
                   "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost",
                   "enemyProjectileSpeed", "manaRegen", "enemyDamage", "enemyHealth"] {
            addSupport(domain: "statSupport", key: id, raw: statSupport[id], label: "hades2.stat." + id)
        }
        for (id, feature) in [("castRuntime", "instantCastCooldown"), ("hexRuntime", "hexAlwaysReady")] {
            let supported = (featureSupport[feature] as? NSNumber).flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil
            }
            if supported == false {
                add(id, "hades2.diagnostics.detail.unsupported", status: "warning")
            } else if supported == true, let observed = diag[id] as? [String: Any], !observed.isEmpty,
                      let data = try? JSONSerialization.data(withJSONObject: observed, options: [.sortedKeys]),
                      let json = String(data: data, encoding: .utf8) {
                add(id, json, ok: true)
            } else {
                add(id, unavailable, status: "unknown")
            }
        }
        let target: [String: Any] = livePID.map { ["kind": "process", "pid": Int32($0)] } ?? ["kind": "observation"]
        return WorkerReply(["diagnostics": diagnosticReport.make(checks: checks, state: liveState)], target: target)
    }
}
