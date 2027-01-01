import Foundation

/// Build the Host report from the exact observation that owns its reply.
/// Only explicit diagnostics read the local documents again.
extension HadesPresence.Observation {
    func diagnostics(_ reply: WorkerReply, desiredSpeed: Double, diagnosticReport: WorkerDiagnosticsReport, saves: CoreSaveService,
                     preferences: VersionedDocumentStore, profiles: ProfileStore,
                     observation: HadesColdConnect.Observation? = nil) -> WorkerReply {
        let identity = diagnosticReport.identity
        let unavailable = "host.diagnostics.detail.unavailable"
        let display = [WorkerConfiguration.displayName]
        var checks = [[String: Any]]()
        func add(_ id: String, _ detail: String, ok: Bool?, status: String? = nil, name: String? = nil,
                 labels: [String] = [], arguments: [String] = []) {
            var row: [String: Any] = ["id": id, "name": name == "speed" ? "host.control.gameSpeed" : "hades.diagnostics." + (name ?? "check." + id),
                                      "ok": ok ?? false, "detail": detail]
            if ok == nil { row["status"] = "unknown" }
            if let status { row["status"] = status }
            if !labels.isEmpty { row["nameArguments"] = labels }
            if !arguments.isEmpty { row["detailArguments"] = arguments }
            checks.append(row)
        }

        add("protocol", "hades.diagnostics.detail.protocolVersion", ok: true, name: "protocol", arguments: [
            String(identity.hostProtocolVersion), String(identity.moduleProtocolVersion), WorkerConfiguration.backendVersion,
        ])
        add("backend", "Swift · " + ProcessInfo.processInfo.operatingSystemVersionString + " · " + CommandLine.arguments[0],
            ok: true, name: "backend")
        add("install", build?.bundle.path ?? "hades.diagnostics.detail.notInstalled", ok: build != nil, labels: display)
        if let build, build.uuid != nil {
            if let mismatch = build.mismatch {
                add("gameBuild", "hades.diagnostics.detail.gameBuildMismatch", ok: false, arguments: [mismatch])
            } else if !build.warnings.isEmpty {
                add("gameBuild", "hades.status.releaseMetadataAdvisory", ok: false, status: "warning",
                    arguments: [build.warnings.joined(separator: ", ")])
            } else {
                add("gameBuild", "hades.diagnostics.detail.gameBuild", ok: true,
                    arguments: [version, build.steam.isEmpty ? "-" : build.steam, build.uuid ?? "-"])
            }
        } else {
            // Without an installed, readable image there is neither a match nor a mismatch.
            add("gameBuild", unavailable, ok: nil)
            checks[checks.count - 1]["diagnostic"] = build?.mismatch
        }
        let symbols = WorkerConfiguration.manifestURL.deletingLastPathComponent().appendingPathComponent("backend/symbols.json")
        if let data = try? BackendFiles.json(Data(contentsOf: symbols)),
           let entries = data["symbols"] as? [String: Any], !entries.isEmpty {
            add("symbols", "hades.diagnostics.detail.symbolCount", ok: true, arguments: [String(entries.count)])
        } else {
            add("symbols", "hades.diagnostics.detail.compatibilityMissing", ok: false)
            checks[checks.count - 1]["diagnostic"] = symbols.path
        }
        add("nativeMailbox", observation == nil ? unavailable : "hades.diagnostics.detail.commandReceived",
            ok: observation == nil ? nil : true, labels: display)
        let roots = saves.spec.roots.map { saves.roots[$0.id]! }
        let present = roots.allSatisfy { (try? saveDirectory($0)) == true }
        add("saves", roots.map(\.path).joined(separator: " · "), ok: roots.isEmpty ? nil : present)
        // The supported game is Intel-only. A verified response from it on
        // Apple Silicon is evidence of Rosetta, unlike install metadata alone.
        #if arch(arm64)
        let translated = observation.map { $0.pid == verifiedTarget?.lifetime.pid } == true
        #else
        let translated = false
        #endif
        add("rosetta", translated ? "hades.diagnostics.detail.rosettaActive" : unavailable,
            ok: translated ? true : nil)
        if ambiguous {
            let failure = BackendTargetError.ambiguous.workerFailure
            add("process", failure.presentation, ok: false, labels: display, arguments: failure.presentationArguments)
        } else if let lifetime, let executable {
            add("process", "hades.diagnostics.detail.processRunning", ok: true,
                labels: display, arguments: [String(lifetime.pid), executable.path])
        } else {
            add("process", "host.diagnostics.detail.notRunning", ok: nil, labels: display)
        }
        if let observation {
            add("connection", "hades.diagnostics.detail.connectedPid", ok: true, name: "connection",
                arguments: [String(observation.pid)])
            if let revision = observation.fields["runtimeRevision"] as? String,
               !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                add("luaRevision", revision, ok: true)
            } else {
                add("luaRevision", unavailable, ok: nil)
            }
            checks.append(contentsOf: observation.sceneChecks)
        } else {
            add("connection", "host.disconnected", ok: nil, name: "connection")
            add("luaRevision", "host.disconnected", ok: nil)
            add("currentScene", "hades.scene.unknown", ok: nil)
            add("hero", unavailable, ok: nil, name: "hero")
        }
        let features = reply.payload["features"] as? HadesPreferences.Fields
        let speed = features?["gameSpeed"] as? HadesPreferences.Fields
        if let presentation = speed?["errorPresentation"] as? String {
            add("speed", presentation, ok: false, name: "speed", arguments: speed?["errorArguments"] as? [String] ?? [])
        } else if let actual = speed?["actual"] as? Double {
            add("speed", "hades.diagnostics.detail.speedObserved", ok: true, name: "speed",
                arguments: [String(format: "%g", desiredSpeed), String(format: "%g", actual)])
            if desiredSpeed.isFinite, actual.isFinite {
                checks[checks.count - 1]["detailPresentation"] = WorkerDiagnosticsReport.presentation(
                    "hades.diagnostics.detail.speedObservedPercent", [WorkerDiagnosticsReport.factor(desiredSpeed), WorkerDiagnosticsReport.factor(actual)])
            }
        } else {
            add("speed", "hades.diagnostics.detail.speedDesired", ok: nil, name: "speed",
                arguments: [String(format: "%g", desiredSpeed)])
            if desiredSpeed.isFinite {
                checks[checks.count - 1]["detailPresentation"] = WorkerDiagnosticsReport.presentation(
                    "hades.diagnostics.detail.speedDesiredPercent", [WorkerDiagnosticsReport.factor(desiredSpeed)])
            }
        }

        let desired: HadesPreferences.Fields?
        do {
            desired = try HadesPreferences.load(from: preferences)
            add("preferences", preferences.path.path, ok: true)
        } catch {
            desired = nil
            add("preferences", (error as? WorkerFailure)?.presentation ?? "hades.error.preferencesReadFailed", ok: false)
        }
        do {
            let count = try profiles.list().count
            add("profiles", "hades.diagnostics.detail.profileCount", ok: true, arguments: [String(count)])
        } catch {
            add("profiles", "hades.error.profileReadFailed", ok: false)
        }
        if let recovery = reply.payload["recovery"] as? [String: Any] {
            if recovery["outcome"] as? String == "unavailable" {
                add("recovery", "hades.error.recoveryFailed", ok: false)
            } else {
                add("recovery", "hades.diagnostics.detail.recoveryPending", ok: false,
                    arguments: [recovery["outcome"] as? String ?? "unknown", recovery["method"] as? String ?? "-",
                                (recovery["pid"] as? NSNumber)?.stringValue ?? "-"])
            }
        } else {
            add("recovery", "hades.diagnostics.detail.recoveryClean", ok: true)
        }
        var state = reply.payload
        state["diagnostics"] = diagnosticReport.make(checks: checks, state: reply.payload,
                                                            additional: ["desired": desired as Any])
        return WorkerReply(state, target: reply.target)
    }
}
