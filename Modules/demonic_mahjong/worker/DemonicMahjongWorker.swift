import Foundation

typealias SelectedWorkerAdapter = DemonicMahjongWorker

final class DemonicMahjongWorker: WorkerAdapter {
    private let target: DemonicMahjongTarget
    private let session: DemonicMahjongSession
    private let saves: WorkerSave<DemonicMahjongSaveCodec>
    private let profiles: DemonicMahjongProfiles
    private let diagnostics = WorkerDiagnosticsReport()
    private let itemNames: DemonicMahjongInventory.NameTerms
    private let relicTerms: DemonicMahjongMapRelics.IDTerms
    private let inventoryCatalog: DemonicMahjongSavedInventory.Catalog
    private var errorState: WorkerErrorObservation?

    init(dataDirectory: URL) throws {
        let manifestURL = WorkerConfiguration.manifestURL
        target = try DemonicMahjongTarget(manifestURL: manifestURL, dataDirectory: dataDirectory)
        session = DemonicMahjongSession(target: target, dataDirectory: dataDirectory)
        profiles = DemonicMahjongProfiles(dataDirectory: dataDirectory)
        let root = manifestURL.deletingLastPathComponent()
        itemNames = try JSONDecoder().decode(DemonicMahjongInventory.NameTerms.self,
            from: Data(contentsOf: root.appendingPathComponent("demonic_mahjong.item_name_terms.json")))
        relicTerms = try JSONDecoder().decode(DemonicMahjongMapRelics.IDTerms.self,
            from: Data(contentsOf: root.appendingPathComponent("demonic_mahjong.relic_id_terms.json")))
        inventoryCatalog = try JSONDecoder().decode(DemonicMahjongSavedInventory.Catalog.self,
            from: Data(contentsOf: root.appendingPathComponent("demonic_mahjong.saved_inventory_catalog.json")))
        saves = try WorkerSave(dataDirectory: dataDirectory,
            codec: DemonicMahjongSaveCodec(catalog: inventoryCatalog, itemNames: itemNames),
            provider: DemonicMahjongSaveProvider())
    }

    static func helper(_ mode: String) -> Int32 {
        mode == MahjongDirectBootstrap.mode ? MahjongDirectBootstrap.serve() : 64
    }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnostics.configure(identity: identity)
    }
    func close() { session.close(); saves.editor.close() }
    func recoverOutcome(requestID: String) throws -> Bool {
        errorState = nil
        session.resetErrorObservation()
        return try session.recoverOutcome(requestID: requestID)
    }
    func stateForError() -> WorkerErrorObservation? {
        defer { errorState = nil }
        return errorState
    }

    private struct WorkbenchEnvelope: Codable {
        let state: WorkbenchState
        let feedback: String?
        private enum Keys: String, CodingKey { case shortcutFeedback }

        init(_ state: WorkbenchState, feedback: WorkbenchState.ShortcutFeedback?) {
            self.state = state
            self.feedback = feedback?.rawValue
        }

        init(from decoder: Decoder) throws {
            state = try WorkbenchState(from: decoder)
            feedback = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .shortcutFeedback)
        }

        func encode(to encoder: Encoder) throws {
            try state.encode(to: encoder)
            var extra = encoder.container(keyedBy: Keys.self)
            try extra.encodeIfPresent(feedback, forKey: .shortcutFeedback)
        }
    }

    private struct ReplyBody: Codable {
        let workbench: WorkbenchEnvelope
        var profiles: BackendValue? = nil
        var shortcuts: BackendValue? = nil
    }

    private func reply(_ observation: DemonicMahjongSession.Observation,
                       tileReplacement: WorkbenchState.Control.SelectionReplacement? = nil,
                       notice: WorkbenchState.ReceiptNotice? = nil,
                       shortcutFeedback: WorkbenchState.ShortcutFeedback? = nil) -> TypedWorkerReply<ReplyBody> {
        let (state, native, scope) = observation
        var observed = WorkbenchState(connected: false, controls: [:])
        observed.notice = notice
        observed.connected = native?.runtimeReady == true
        observed.status = .init("demonicMahjong.status." + (observed.connected ? "connected" : state.rawValue))
        observed.gameVersion = state == .verified ? target.version : nil
        observed.connectionMode = .attachable
        var issues: [String: WorkbenchState.Text] = [:]
        if state != .verified {
            issues["connect"] = .init("demonicMahjong.status." + state.rawValue)
        }
        if state == .absent && !target.launchAvailable() {
            issues["launch"] = .init("demonicMahjong.status.notInstalled")
        }
        observed.sessionIssues = issues.isEmpty ? nil : issues
        let profile = native.flatMap { $0.profileConsistent ? $0 : nil }
        DemonicMahjongProgression.project(&observed, owner: profile?.profileOwner,
            balances: profile?.currencies, writable: profile?.currencyWritable == true && session.mutationReady)
        DemonicMahjongScopedToggle.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongScoreEffects.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongCountGuards.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongGuards.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongProgressionWorkbench.projectCharacters(&observed, owner: profile?.profileOwner,
            catalog: profile?.characterCatalog, rows: profile?.roles, writable: session.mutationReady)
        DemonicMahjongProgressionWorkbench.projectCollections(&observed, owner: profile?.profileOwner,
            collections: profile?.collections, patterns: profile?.patterns, writable: session.mutationReady,
            names: itemNames, relicTerms: relicTerms, offeringCatalog: inventoryCatalog)
        DemonicMahjongDifficulty.project(&observed, owner: profile?.profileOwner,
            status: profile?.difficulty, writable: session.mutationReady)
        DemonicMahjongTalents.project(&observed, owner: profile?.profileOwner,
            rows: profile?.talents, writable: session.mutationReady)
        DemonicMahjongMatch.project(&observed, status: native?.match, mapVitals: native?.mapVitals,
            writable: session.mutationReady)
        DemonicMahjongCorpsePoison.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongChallenge.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongEventChoice.project(&observed, status: native?.eventChoice, writable: session.mutationReady)
        DemonicMahjongNextDraw.project(&observed, status: native?.nextDraw, writable: session.mutationReady)
        DemonicMahjongTiles.project(&observed, status: native?.tiles, writable: session.mutationReady,
            replacement: tileReplacement)
        DemonicMahjongInventoryWorkbench.project(&observed, inventory: native?.inventory,
            spiritProgress: native?.spiritProgress, mapSpirits: native?.mapSpirits,
            mapRelics: native?.mapRelics, mapOfferings: native?.mapOfferings,
            writable: session.mutationReady, names: itemNames, relicTerms: relicTerms,
            offeringCatalog: inventoryCatalog)
        DemonicMahjongAltar.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongShop.project(&observed, status: native, writable: session.mutationReady, names: itemNames)
        DemonicMahjongGoldMultiplier.project(&observed, status: native, writable: session.mutationReady)
        DemonicMahjongEconomy.project(&observed, status: native?.economy, writable: session.mutationReady)
        DemonicMahjongSpeed.project(&observed, status: native, writable: session.mutationReady,
                                    desiredPoints: session.desiredSpeed)
        session.desiredSettings.project(&observed, status: native, writable: session.mutationReady)
        observed.settings = session.desiredSettings.fields
        if observed.connected && session.hasRestorableSettings(native) { observed.waiting = true }
        let availability = state == .absent ? target.maintenanceAvailability() : (prepare: false, restore: false)
        for (id, enabled) in [("prepare", availability.prepare), ("restore", availability.restore)] {
            observed.controls[id] = .init(issue: enabled ? nil : .init("demonicMahjong.status.maintenanceUnavailable"))
        }
        return TypedWorkerReply(body: ReplyBody(workbench: WorkbenchEnvelope(observed, feedback: shortcutFeedback)), target: scope)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        errorState = nil
        session.resetErrorObservation()
        do { return try dispatch(request) }
        catch let failure as WorkerFailure {
            if let observation = session.refusalObservation, !failure.outcomeUnknown {
                let report = reply(observation, notice: .init(text: .init(failure.presentation,
                    arguments: failure.presentationArguments), tone: .warning))
                if let data = try? JSONEncoder().encode(report.body),
                   let fields = try? JSONDecoder().decode(BackendFields.self, from: data) {
                    errorState = .init(fields: fields, target: report.target)
                }
            }
            throw failure
        }
    }

    private func dispatch(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command.hasPrefix("save_editor_"), SelectedWorkerCommand(rawValue: request.command) != nil {
            return WorkerReply(try saves.dispatch(request.command, params: request.moduleParameters())).wireResponse
        }
        guard let command = SelectedWorkerCommand(rawValue: request.command) else {
            throw WorkerFailure.invalid("Unknown command")
        }
        switch command {
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
            return try profile(command, request: request)
        case .status, .diagnostics, .launch, .connect, .disconnect, .localDisconnect, .prepare, .restore,
             .disableAll, .localDisableAll, .quit, .localQuit:
            guard request.params.isEmpty else { throw WorkerFailure.invalid("Unsupported command parameters") }
        default: break // Mutations validate their own exact operands.
        }
        if let delta = try DemonicMahjongSettings.delta(command: command.rawValue, fields: request.params) {
            let deadline = request.replyDeadline(timeout: command.timeout)
            if command == .setGameSpeed {
                let actual = try session.setSpeed(.init(points: delta.points), requestID: request.id, until: deadline)
                let effective = actual.1?.runtimeReady == true && actual.1?.speed == Double(delta.points) / 100
                return reply(actual, shortcutFeedback: effective ? nil : .deferred)
            }
            // Ownerless requests configure durable preferences; a live bound
            // request remains subject to its original provider's exact owner.
            let action: DemonicMahjongMutation?
            switch command {
            case .setMatchGuard:
                action = request.params["guardOwner"] != nil ? try DemonicMahjongGuards.Request(request.params).mutation() : nil
            case .setMatchCountGuard:
                action = request.params["countGuardOwner"] != nil ? try DemonicMahjongCountGuards.Request(request.params).mutation() : nil
            case .keepOfferings, .freeMeta, .goldGuard, .altarGuard:
                let kind = DemonicMahjongScopedToggle.Kind(rawValue: command.rawValue)!
                action = request.params[kind.bindingKey] != nil ? try DemonicMahjongScopedToggle.Request(kind: kind, params: request.params).mutation() : nil
            case .setScorePreference:
                action = request.params["scoreEffectOwner"] != nil ? try DemonicMahjongScoreEffects.Request(request.params).mutation() : nil
            case .goldMultiplier:
                action = request.params["goldMultiplierOwner"] != nil ? try DemonicMahjongGoldMultiplier.Request(request.params).mutation() : nil
            default: throw WorkerFailure.invalid("Invalid trainer setting")
            }
            let observation = try session.setPreference(delta, action: action, requestID: request.id, until: deadline)
            let feedback: WorkbenchState.ShortcutFeedback?
            if action == nil {
                feedback = delta.key.boolean && delta.points == 0 ? .disabled : .deferred
            } else if delta.key.boolean {
                let enabled = delta.points == 1
                let active = observation.1.flatMap { delta.key.observedActive($0) }
                if !enabled {
                    feedback = active == true ? .unconfirmed : .disabled
                } else {
                    feedback = active == true ? .enabled : .deferred
                }
            } else {
                feedback = nil
            }
            return reply(observation, shortcutFeedback: feedback)
        }
        switch command {
        case .status: return reply(try session.status())
        case .diagnostics: return diagnose()
        case .launch:
            try target.launch()
            return reply((.unknown, nil, .observation))
        case .connect:
            let deadline = request.replyDeadline(timeout: command.timeout)
            let observation = try session.connect(until: deadline)
            return reply(try session.applyPendingSettings(after: observation, requestID: request.id, until: deadline))
        case .prepare, .restore:
            try target.prepare(restore: request.command == SelectedWorkerCommand.restore.rawValue)
            session.close()
            return reply((target.independentStatus(), nil, .observation))
        case .disconnect, .quit:
            let scope = try session.disconnect(requestID: request.id, until: request.replyDeadline(timeout: command.timeout),
                                               resetDesired: command == .quit)
            return reply((target.independentStatus(), nil, scope))
        case .localDisconnect, .localDisableAll, .localQuit:
            return reply(session.localCleanup(resetDesired: command != .localDisconnect),
                         shortcutFeedback: command == .localDisableAll ? .unconfirmed : nil)
        case .restoreSettings:
            return reply(try session.restoreSettings(request.params))
        case .disableAll:
            let observation = try session.disableAll(requestID: request.id, until: request.replyDeadline(timeout: command.timeout))
            let feedback: WorkbenchState.ShortcutFeedback
            if let native = observation.1, native.runtimeReady {
                feedback = session.desiredSettings.isSatisfied(status: native) ? .disabled : .unconfirmed
            } else {
                feedback = .deferred
            }
            return reply(observation, shortcutFeedback: feedback)
        case .setProfileCurrency:
            let edit = try DemonicMahjongProgression.CurrencyRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: SelectedWorkerCommand.setProfileCurrency.timeout)))
        case .unlockPattern, .unlockAllPatterns:
            let edit = try DemonicMahjongPatterns.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .unlockCharacter, .unlockAllCharacters:
            let edit = try DemonicMahjongRoleUnlock.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .discoverSpiritCollection, .discoverRelicCollection, .discoverOfferingCollection,
             .discoverTileCollection, .discoverAllCollections:
            let edit = try DemonicMahjongCollectionDiscovery.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .unlockSpiritAvailability, .unlockRelicAvailability, .unlockAllAvailability:
            let edit = try DemonicMahjongEligibility.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .unlockDifficulty:
            let edit = try DemonicMahjongDifficulty.Request(params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .unlockTalent, .setTalentLevel:
            let edit = try DemonicMahjongTalents.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .raiseCharacterLevel, .maxCharacterLevels, .setActiveSkillLevel, .setPassiveSkillLevel:
            let edit = try DemonicMahjongRoles.Request(method: command.rawValue, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .setDrawsRemaining:
            let edit = try DemonicMahjongMatch.DrawRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: SelectedWorkerCommand.setDrawsRemaining.timeout)))
        case .setMatchScore:
            let edit = try DemonicMahjongMatch.ScoreRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: SelectedWorkerCommand.setMatchScore.timeout)))
        case .setMatchWinSlots:
            let edit = try DemonicMahjongMatch.WinRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: SelectedWorkerCommand.setMatchWinSlots.timeout)))
        case .setMatchVital:
            let edit = try DemonicMahjongMatch.VitalRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .replaceHandTile, .replaceDeckTile, .removeDeckTile, .addDeckTile,
             .setHandTileSpirit, .setHandTileVariant, .addHandTile, .removeHandTile:
            let edit = try DemonicMahjongTiles.Request(command: command.rawValue, fields: request.params)
            let observation = try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout))
            let feedback: WorkbenchState.ShortcutFeedback? = (command == .addHandTile || command == .addDeckTile) ? .completed : nil
            return reply(observation, tileReplacement: edit.replacement(observation.1?.tiles), shortcutFeedback: feedback)
        case .clearCorpsePoison:
            let edit = try DemonicMahjongCorpsePoison.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)), shortcutFeedback: .completed)
        case .setOneHealth:
            let edit = try DemonicMahjongChallenge.Request(request.params)
            let observation = try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout))
            let feedback: WorkbenchState.ShortcutFeedback = edit.enabled
                ? (observation.1?.oneHealth == true ? .enabled : .deferred)
                : (observation.1?.oneHealth == false ? .disabled : .deferred)
            return reply(observation, shortcutFeedback: feedback)
        case .setScoreEffect:
            guard case .string(let kind) = request.params["effect"], kind == "base" || kind == "fan" else {
                throw WorkerFailure.invalid("Owner-bound score target required")
            }
            let edit = try DemonicMahjongScoreEffects.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .setScoreLock:
            let edit = try DemonicMahjongScoreEffects.LockRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .nextEvent:
            let edit = try DemonicMahjongEventChoice.Request(command: command.rawValue, fields: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)),
                notice: .init(text: .init(edit.target == -1 ? "demonicMahjong.nextEvent.cleared" : "demonicMahjong.nextEvent.queued"), tone: .information),
                shortcutFeedback: edit.target == -1 ? .disabled : .deferred)
        case .nextPlayerDraw:
            let edit = try DemonicMahjongNextDraw.Request(command: command.rawValue, fields: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)),
                notice: .init(text: .init(edit.target == 0 ? "demonicMahjong.nextDraw.cleared" : "demonicMahjong.nextDraw.queued"),
                              tone: .information),
                shortcutFeedback: edit.target == 0 ? .disabled : .deferred)
        case .chooseShopStock:
            let edit = try DemonicMahjongShop.StockRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)),
                notice: .init(text: .init(edit.cancel ? "demonicMahjong.shop.stockCancelled" : "demonicMahjong.shop.stockQueued"), tone: .information),
                shortcutFeedback: edit.cancel ? .disabled : .deferred)
        case .altarReroll:
            let edit = try DemonicMahjongAltar.ForceRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)), shortcutFeedback: .completed)
        case .spiritGrowth, .spiritCharge:
            let kind = DemonicMahjongSpiritProgress.Kind(rawValue: command.rawValue)!
            let edit = try DemonicMahjongSpiritProgress.Request(kind: kind, params: request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .discoverCollectionEntry:
            let mutation = try DemonicMahjongProgressionWorkbench.discoverEntryMutation(request.params)
            return reply(try session.mutate(mutation, requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .unlockCollectionAvailability:
            let mutation = try DemonicMahjongProgressionWorkbench.unlockAvailabilityMutation(request.params)
            return reply(try session.mutate(mutation, requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .acquireMapItem:
            let mutation = try DemonicMahjongInventoryWorkbench.acquireMutation(request.params)
            return reply(try session.mutate(mutation, requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .replaceMapItem:
            let mutation = try DemonicMahjongInventoryWorkbench.replaceMutation(request.params)
            return reply(try session.mutate(mutation, requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .removeInventoryItem:
            let mutation = try DemonicMahjongInventoryWorkbench.removeMutation(request.params)
            return reply(try session.mutate(mutation, requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .mapSpiritReplace:
            let edit = try DemonicMahjongMapSpirits.ReplaceRequest(request.params)
            guard edit.newId != 0 else { throw WorkerFailure.invalid("Missing Figurine replacement") }
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .mapSpiritAcquire:
            let edit = try DemonicMahjongMapSpirits.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .mapOffering:
            let edit = try DemonicMahjongMapOfferings.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .mapRelic:
            let edit = try DemonicMahjongMapRelics.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .refreshShop:
            let edit = try DemonicMahjongShop.RefreshRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)), shortcutFeedback: .completed)
        case .setMapEconomy:
            let edit = try DemonicMahjongEconomy.Request(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)))
        case .winMatch:
            let edit = try DemonicMahjongMatch.ForceWinRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: command.timeout)), shortcutFeedback: .completed)
        case .removeSpirit:
            if request.params["mapSpiritOwner"] != nil {
                let edit = try DemonicMahjongMapSpirits.ReplaceRequest(request.params)
                guard edit.newId == 0 else { throw WorkerFailure.invalid("Unexpected Figurine replacement") }
                return reply(try session.mutate(edit.mutation(), requestID: request.id,
                    until: request.replyDeadline(timeout: command.timeout)))
            }
            let edit = try DemonicMahjongInventory.RemoveSpiritRequest(request.params)
            return reply(try session.mutate(edit.mutation(), requestID: request.id,
                until: request.replyDeadline(timeout: SelectedWorkerCommand.removeSpirit.timeout)))
        default: throw WorkerFailure.invalid("Unknown command")
        }
    }

    private func profile(_ command: SelectedWorkerCommand, request: WorkerInvocation) throws -> any WorkerResponse {
        let action: ProfileCommandAction = switch command {
        case .saveProfile: .save
        case .loadProfile: .load
        case .deleteProfile: .delete
        case .manageNewerProfile: .manageNewer
        default: .list
        }
        let (result, loaded) = try profiles.run(action, params: request.moduleParameters(), current: session.desiredSettings)
        guard let loaded else { return WorkerReply(result).wireResponse }
        let observation = try session.loadPreferences(loaded, requestID: request.id,
                                               until: request.replyDeadline(timeout: command.timeout))
        let receipt = reply(observation)
        var body = receipt.body
        body.profiles = try result["profiles"].map(BackendValue.init)
        body.shortcuts = try result["shortcuts"].map(BackendValue.init)
        return TypedWorkerReply(body: body, target: receipt.target)
    }

    private func diagnose() -> any WorkerResponse {
        let (state, native, scope) = session.passiveObservation()
        let connected = native?.runtimeReady == true
        let usable = connected || state == .verified || state == .absent
        let detailKey = "demonicMahjong.status." + (connected ? "connected" : state.rawValue)
        var checks: [[String: Any]] = [
            ["id": "game", "name": "demonicMahjong.diagnostics.game", "ok": usable, "detail": detailKey]
        ]
        for (name, count) in [("profiles", try? profiles.count()), ("saves", try? saves.service.resolve().count)] {
            let key = "demonicMahjong.diagnostics." + name
            checks.append(["id": name, "name": key, "ok": count != nil,
                           "detail": count == nil ? "demonicMahjong.diagnostics.unreadable" : key + ".count",
                           "detailArguments": count.map { [String($0)] } ?? []])
        }
        let reportState: [String: Any] = [
            "runtime": connected ? "connected" : state.rawValue,
            "connected": connected,
            "preparation": target.preparationState(),
            "settings": session.desiredSettings.fields.mapValues(\.foundation),
        ]
        return WorkerReply(["diagnostics": diagnostics.make(checks: checks, state: reportState)], scope: scope).wireResponse
    }

}
