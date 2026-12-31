import Foundation

enum ProgressionWireFixture {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(description: message) }
    }

    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let source: BackendFields = ["currency": .string("merit"), "profileOwner": .string(owner), "value": .integer(500)]
        let request = try DemonicMahjongProgression.CurrencyRequest(source)
        try check(request.packet == "currency:0123456789abcdef0123456789abcdef:merit:500", "request has exact bound native owner")
        for replacement in [
            ["currency": BackendValue.string("cashTokenCount")],
            ["profileOwner": .string("")],
            ["profileOwner": .string("0123456789ABCDEF0123456789ABCDEF")],
            ["value": .bool(true)],
            ["value": .real(0.5)],
            ["value": .integer(-1)],
            ["value": .integer(Int64(Int32.max) + 1)],
            ["extra": .bool(true)],
        ] {
            let invalid = source.merging(replacement) { _, new in new }
            var rejected = false
            do { _ = try DemonicMahjongProgression.CurrencyRequest(invalid) }
            catch is WorkerFailure { rejected = true }
            try check(rejected, "invalid native currency request")
        }
        let balances: [String: Int32] = ["lowTokenCount": 500, "premiumTokenCount": 9]
        try check(request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "native confirmed exact effect")
        try check(!request.confirms(command: "status", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "ordinary status is not mutation proof")
        try check(!request.confirms(command: "currency", echoedCurrency: "essence", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: balances), "wrong currency echo")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: "replaced", requested: 500, actual: 500, statusOwner: owner, balances: balances), "wrong profile owner")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: owner, balances: ["lowTokenCount": 499]), "actual result differs")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 500, statusOwner: "other", balances: balances), "nested status belongs to another profile")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 499, actual: 500, statusOwner: owner, balances: balances), "requested echo differs")
        try check(!request.confirms(command: "currency", echoedCurrency: "merit", owner: owner, requested: 500, actual: 499, statusOwner: owner, balances: balances), "actual echo differs")
        let patternBinding: BackendFields = ["profileOwner": .string(owner), "patternCatalog": .string("1,27,140")]
        let all = try DemonicMahjongPatterns.Request(method: "unlock_all_patterns", params: patternBinding)
        try check(all.packet == "pattern:\(owner):0:1,27,140", "whole exact current catalog packet")
        let one = try DemonicMahjongPatterns.Request(method: "unlock_pattern", params: patternBinding.merging(["id": .string("27")]) { _, new in new })
        try check(one.packet == "pattern:\(owner):27:1,27,140", "selected pattern packet")
        let partial = DemonicMahjongPatterns.Status(catalog: [1, 27, 140], unlocked: [27])
        let complete = DemonicMahjongPatterns.Status(catalog: [1, 27, 140], unlocked: [1, 27, 140])
        try check(!all.confirms(command: "pattern", echoedOwner: owner, requested: 0, actual: 0, statusOwner: owner, status: partial), "partial bulk unlock is unconfirmed")
        try check(all.confirms(command: "pattern", echoedOwner: owner, requested: 0, actual: 0, statusOwner: owner, status: complete), "complete current catalog unlocked")
        try check(one.confirms(command: "pattern", echoedOwner: owner, requested: 27, actual: 27, statusOwner: owner, status: partial), "single catalog entry confirmed")
        try check(!one.admits(owner: owner, status: .init(catalog: [1, 27, 139], unlocked: [])), "changed catalog cannot retarget")
        try check(!one.admits(owner: "other", status: partial), "wrong profile unavailable")
        for csv in ["", "1,1", "1,027", "1,27,", "-1", "1,2147483648"] {
            let changed = patternBinding.merging(["patternCatalog": .string(csv)]) { _, new in new }
            var rejected = false
            do { _ = try DemonicMahjongPatterns.Request(method: "unlock_all_patterns", params: changed) }
            catch is WorkerFailure { rejected = true }
            try check(rejected, "malformed pattern catalog rejected")
        }
        var patternPage = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongPatterns.project(&patternPage, owner: owner, status: partial, writable: true)
        try check(patternPage.controls["unlockPatternChoice"]?.choices?.count == 3 && patternPage.controls["unlockPattern"]?.binding == patternBinding, "exact native catalog UI binding")
        try check(patternPage.controls["unlockPatternChoice"]?.choices?[1].names?["zh-CN"] == "平和", "real localized pattern names")
        patternPage.connected = false
        DemonicMahjongPatterns.project(&patternPage, owner: owner, status: partial, writable: true)
        try check(patternPage.controls["unlockAllPatterns"]?.binding == nil && patternPage.controls["unlockPatternChoice"]?.choices?.isEmpty == true, "detached catalog carries no authority")
        let roleBinding: BackendFields = ["profileOwner": .string(owner), "roleRoster": .string("1,4")]
        let max = try DemonicMahjongRoles.Request(method: "max_character_levels", params: roleBinding)
        let raise = try DemonicMahjongRoles.Request(method: "raise_character_level", params: roleBinding.merging(["character": .string("1"),"level":.integer(4)]) { _, new in new })
        let low = DemonicMahjongRoles.Row(id:1,level:2,active:1,passive:1,pool:true,exclusive:false)
        let high = DemonicMahjongRoles.Row(id:4,level:7,active:3,passive:3,pool:true,exclusive:true)
        let maxFirst = DemonicMahjongRoles.Row(id:1,level:7,active:3,passive:3,pool:true,exclusive:true)
        let four = DemonicMahjongRoles.Row(id:1,level:4,active:2,passive:2,pool:true,exclusive:false)
        try check(max.packet == "role_level:\(owner):0:7:1,4" && raise.packet == "role_level:\(owner):1:4:1,4", "native roster bound packets")
        try check(raise.admits(owner:owner, rows:[low,high]) && !raise.admits(owner:owner, rows:[maxFirst,high]), "live raise cannot lower an existing role")
        try check(!max.confirms(command:"role_level",echoedOwner:owner,echoedID:"0",requested:7,actual:7,statusOwner:owner,rows:[low,high]), "partial max receipt refused")
        try check(max.confirms(command:"role_level",echoedOwner:owner,echoedID:"0",requested:7,actual:7,statusOwner:owner,rows:[maxFirst,high]), "all exact owned roles maxed")
        let independentlyLowered = DemonicMahjongRoles.Row(id:1,level:7,active:1,passive:3,pool:true,exclusive:true)
        try check(!max.confirms(command:"role_level",echoedOwner:owner,echoedID:"0",requested:7,actual:7,statusOwner:owner,rows:[independentlyLowered,high]), "level seven alone cannot confirm all supported skills maxed")
        try check(raise.confirms(command:"role_level",echoedOwner:owner,echoedID:"1",requested:4,actual:4,statusOwner:owner,rows:[four,high]), "one exact role raised")
        try check(!max.admits(owner:owner,rows:[maxFirst]) && !max.admits(owner:"other",rows:[maxFirst,high]), "stale roster/owner refuses")
        var rolesPage = WorkbenchState(connected:true,controls:[:])
        DemonicMahjongRoles.project(&rolesPage,owner:owner,rows:[low,high],writable:true)
        try check(rolesPage.controls["characterLevelSubject"]?.choices?.first?.names?["zh-CN"] == "僵尸·馋宝", "owned native role name")
        try check(rolesPage.controls["characterLevel"]?.variants?["1"]?.minimum == .integer(2) && rolesPage.controls["maxCharacterLevels"]?.binding == roleBinding, "exact per-role lower bound and roster authority")
        try check(rolesPage.controls["setActiveSkillLevel"]?.binding == roleBinding && rolesPage.controls["activeSkillLevel"]?.variants?["1"]?.value == .integer(1), "independent saved skill edit in same owner editor")
        let activeSkill=try DemonicMahjongRoles.Request(method:"set_active_skill_level",params:roleBinding.merging(["character":.string("1"),"level":.integer(3)]){_,new in new})
        let passiveSkill=try DemonicMahjongRoles.Request(method:"set_passive_skill_level",params:roleBinding.merging(["character":.string("1"),"level":.integer(3)]){_,new in new})
        let activeChanged=DemonicMahjongRoles.Row(id:1,level:2,active:3,passive:1,pool:true,exclusive:false)
        let passiveChanged=DemonicMahjongRoles.Row(id:1,level:2,active:1,passive:3,pool:true,exclusive:false)
        try check(activeSkill.packet=="role_skill_active:\(owner):1:3:1,4"&&passiveSkill.packet=="role_skill_passive:\(owner):1:3:1,4","distinct exact native skill commands")
        try check(activeSkill.confirms(command:"role_skill_active",echoedOwner:owner,echoedID:"1",requested:3,actual:3,statusOwner:owner,rows:[activeChanged,high]),"exact active skill")
        try check(passiveSkill.confirms(command:"role_skill_passive",echoedOwner:owner,echoedID:"1",requested:3,actual:3,statusOwner:owner,rows:[passiveChanged,high]),"exact passive skill")
        try check(!passiveSkill.confirms(command:"role_skill_passive",echoedOwner:owner,echoedID:"1",requested:3,actual:3,statusOwner:owner,rows:[activeChanged,high]),"cannot substitute active for passive")
        rolesPage.connected=false
        DemonicMahjongRoles.project(&rolesPage,owner:owner,rows:[low,high],writable:true)
        try check(rolesPage.controls["maxCharacterLevels"]?.binding == nil, "disconnected cannot carry old role roster")
        let unlockBinding: BackendFields = ["profileOwner": .string(owner), "roleCatalog": .string("33,1,4")]
        let unlock = try DemonicMahjongRoleUnlock.Request(method:"unlock_character",params:unlockBinding.merging(["id":.string("4")]) { _, new in new })
        let unlockAll = try DemonicMahjongRoleUnlock.Request(method:"unlock_all_characters",params:unlockBinding)
        let locked = DemonicMahjongRoleUnlock.Status(catalog:[33,1,4],unlocked:[1])
        let partly = DemonicMahjongRoleUnlock.Status(catalog:[33,1,4],unlocked:[1,4])
        let unlocked = DemonicMahjongRoleUnlock.Status(catalog:[33,1,4],unlocked:[33,1,4])
        try check(unlock.packet == "role_unlock:\(owner):4:33,1,4" && unlockAll.packet == "role_unlock:\(owner):0:33,1,4","native UI catalog order retained")
        try check(unlock.confirms(command:"role_unlock",echoedOwner:owner,requested:4,actual:4,statusOwner:owner,status:partly),"one character unlocked")
        try check(!unlockAll.confirms(command:"role_unlock",echoedOwner:owner,requested:0,actual:0,statusOwner:owner,status:partly),"partial batch not completed")
        try check(unlockAll.confirms(command:"role_unlock",echoedOwner:owner,requested:0,actual:0,statusOwner:owner,status:unlocked),"all actual eligible characters owned")
        try check(!unlockAll.admits(owner:owner,status:.init(catalog:[1,4],unlocked:[1,4])),"catalog changed after DLC availability")
        var unlockPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongRoleUnlock.project(&unlockPage,owner:owner,status:locked,writable:true)
        try check(unlockPage.controls["unlockCharacterChoice"]?.choices?.first?.names?["en"] == "Wither" && unlockPage.controls["unlockAllCharacters"]?.binding == unlockBinding,"actual character catalog and names")
        unlockPage.connected=false
        DemonicMahjongRoleUnlock.project(&unlockPage,owner:owner,status:locked,writable:true)
        try check(unlockPage.controls["unlockCharacter"]?.binding == nil,"stale owner not exposed")
        let collectionBinding: BackendFields=["profileOwner":.string(owner),"collectionCatalog":.string("1,2;4;5,6;7,8")]
        let discoverAll=try DemonicMahjongCollectionDiscovery.Request(method:"discover_all_collections",params:collectionBinding)
        let discoverTile=try DemonicMahjongCollectionDiscovery.Request(method:"discover_tile_collection",
            params:["profileOwner":.string(owner),"collectionCatalog":.string("7,8"),"id":.string("8")])
        typealias Catalog=DemonicMahjongCollectionDiscovery.Catalog
        typealias Collections=DemonicMahjongCollectionDiscovery.Status
        let spiritual=Catalog(catalog:[1,2],discovered:[1,2],terms:["1":"LingYong/Individual/1_real/Name"])
        let relics=Catalog(catalog:[4],discovered:[4],terms:[:])
        let offerings=Catalog(catalog:[5,6],discovered:[5,6],terms:[:])
        let incomplete=Catalog(catalog:[7,8],discovered:[7],terms:["7":"BaoLing/Individual/7/Name"])
        let completeTiles=Catalog(catalog:[7,8],discovered:[7,8],terms:[:])
        let incompleteCollections=Collections(spirit:spiritual,relic:relics,offering:offerings,tile:incomplete)
        let completeCollections=Collections(spirit:spiritual,relic:relics,offering:offerings,tile:completeTiles)
        try check(discoverAll.packet=="discover:\(owner):4:0:1,2;4;5,6;7,8" && discoverTile.packet=="discover:\(owner):3:8:7,8","distinct exact category and whole catalog packets")
        try check(!discoverAll.confirms(command:"discover",echoedOwner:owner,echoedDomain:"all",requested:0,actual:0,statusOwner:owner,status:incompleteCollections),"partial discovery cannot claim full success")
        try check(discoverAll.confirms(command:"discover",echoedOwner:owner,echoedDomain:"all",requested:0,actual:0,statusOwner:owner,status:completeCollections),"all four real discovery catalog memberships read back")
        try check(discoverTile.confirms(command:"discover",echoedOwner:owner,echoedDomain:"tile",requested:8,actual:8,statusOwner:owner,status:completeCollections),"selected tile discovered")
        try check(!discoverTile.confirms(command:"discover",echoedOwner:owner,echoedDomain:"offering",requested:8,actual:8,statusOwner:owner,status:completeCollections),"wrong collection cannot share a receipt")
        try check(!discoverAll.admits(owner:owner,status:.init(spirit:spiritual,relic:relics,offering:nil,tile:completeTiles)),"missing category disables batch only")
        var collectionPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongCollectionDiscovery.project(&collectionPage,owner:owner,status:incompleteCollections,writable:true,
            names:["LingYong/Individual/1_real/Name":["en":"Actual Figurine","zh-CN":"真实灵俑"]])
        try check(collectionPage.controls["unlockSpiritCollectionChoice"]?.choices?.first?.names?["en"]=="Actual Figurine","exact native resource term label")
        try check(collectionPage.controls["unlockAllCollections"]?.binding==collectionBinding,"batch authority exact four catalogs")
        // Actual installed catalog examples: relic 10020 names term 10019,
        // and the DLC tribute 20028 deliberately uses a LingYong key.
        let relicTerm="Relic/Individual/10019_f9fbc151ce04eda4cbb0afd19484f9f6/Name"
        let DLCOfferingTerm="LingYong/Individual/20028_ea486e14324412b4da9c873b8df5ebe7/Name"
        let exactTerms=Collections(spirit:spiritual,
            relic:.init(catalog:[10020],discovered:[],terms:["10020":relicTerm]),
            offering:.init(catalog:[20028],discovered:[],terms:["20028":DLCOfferingTerm]),tile:incomplete)
        DemonicMahjongCollectionDiscovery.project(&collectionPage,owner:owner,status:exactTerms,writable:true,
            names:[relicTerm:["en":"Mount Tai Rock","zh-CN":"泰山石"],
                   DLCOfferingTerm:["en":"Replicate lv.1","zh-CN":"复刻 lv.1"]])
        try check(collectionPage.controls["unlockRelicCollectionChoice"]?.choices?.first?.names?["en"]=="Mount Tai Rock" &&
            collectionPage.controls["unlockOfferingCollectionChoice"]?.choices?.first?.names?["zh-CN"]=="复刻 lv.1",
            "runtime exact signed localization terms need not resemble the catalog ID/domain")

        DemonicMahjongCollectionDiscovery.project(&collectionPage,owner:owner,status:.init(spirit:spiritual,relic:nil,offering:offerings,tile:incomplete),writable:true)
        try check(collectionPage.controls["unlockAllCollections"]?.binding==nil && collectionPage.controls["unlockSpiritCollection"]?.binding != nil,"partial catalog keeps unrelated categories usable")
        let eligibilityBinding:BackendFields=["profileOwner":.string(owner),"eligibilityCatalog":.string("2;4")]
        let availabilityAll=try DemonicMahjongEligibility.Request(method:"unlock_all_availability",params:eligibilityBinding)
        let availabilityOne=try DemonicMahjongEligibility.Request(method:"unlock_spirit_availability",
            params:["profileOwner":.string(owner),"eligibilityCatalog":.string("2"),"id":.string("2")])
        let notYet=Catalog(catalog:[1,2],discovered:[1,2],terms:[:],eligibility:.init(catalog:[2],unlocked:[]))
        let availableSpirit=Catalog(catalog:[1,2],discovered:[1,2],terms:[:],eligibility:.init(catalog:[2],unlocked:[2]))
        let availableRelic=Catalog(catalog:[4],discovered:[],terms:[:],eligibility:.init(catalog:[4],unlocked:[4]))
        let beforeEligibility=Collections(spirit:notYet,relic:availableRelic,offering:offerings,tile:completeTiles)
        let afterEligibility=Collections(spirit:availableSpirit,relic:availableRelic,offering:offerings,tile:completeTiles)
        try check(availabilityAll.packet=="eligibility:\(owner):2:0:2;4" && availabilityOne.packet=="eligibility:\(owner):0:2:2","distinct real eligibility packet")
        try check(!availabilityAll.confirms(command:"eligibility",echoedOwner:owner,echoedDomain:"all",requested:0,actual:0,statusOwner:owner,status:beforeEligibility),"discovery is not acquisition eligibility")
        try check(availabilityAll.confirms(command:"eligibility",echoedOwner:owner,echoedDomain:"all",requested:0,actual:0,statusOwner:owner,status:afterEligibility),"all needed availability unlocked, independent of discovery")
        try check(availabilityOne.confirms(command:"eligibility",echoedOwner:owner,echoedDomain:"spirit",requested:2,actual:2,statusOwner:owner,status:afterEligibility),"selected local eligibility unlocked")
        var eligibilityPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongCollectionDiscovery.project(&eligibilityPage,owner:owner,status:beforeEligibility,writable:true)
        DemonicMahjongEligibility.project(&eligibilityPage,owner:owner,status:beforeEligibility,writable:true)
        try check(eligibilityPage.controls["unlockSpiritCollectionChoice"]?.choices?.count==2 &&
            eligibilityPage.controls["unlockSpiritCollection"]?.allowedSubjects==["1","2"] &&
            eligibilityPage.controls["unlockSpiritAvailability"]?.allowedSubjects==["2"],"one generic selector distinct discovery/eligibility authority")
        try check(eligibilityPage.controls["unlockAllAvailability"]?.binding==eligibilityBinding,"exact native batch availability")
        let malformed=Collections(spirit:.init(catalog:[1],discovered:[1],terms:[:],eligibility:.init(catalog:[2],unlocked:[])),relic:availableRelic,offering:offerings,tile:completeTiles)
        DemonicMahjongCollectionDiscovery.project(&eligibilityPage,owner:owner,status:malformed,writable:true)
        DemonicMahjongEligibility.project(&eligibilityPage,owner:owner,status:malformed,writable:true)
        try check(eligibilityPage.controls["unlockSpiritAvailability"]?.binding==nil&&eligibilityPage.controls["unlockSpiritCollection"]?.binding != nil,"malformed eligibility cannot erase real discovery")
        let talentBinding:BackendFields=["profileOwner":.string(owner),"talentRoster":.string("10,200")]
        let setTalent=try DemonicMahjongTalents.Request(method:"set_talent_level",params:talentBinding.merging(["talent":.string("200"),"level":.integer(4)]){_,new in new})
        let unlockTalent=try DemonicMahjongTalents.Request(method:"unlock_talent",params:talentBinding.merging(["talent":.string("200")]){_,new in new})
        let otherTalent=DemonicMahjongTalents.Row(id:10,level:0,maximum:2,cost:0,prices:[500,1000])
        let currentTalent=DemonicMahjongTalents.Row(id:200,level:1,maximum:4,cost:200,prices:[200,400,1000,1500])
        let maxTalent=DemonicMahjongTalents.Row(id:200,level:4,maximum:4,cost:3100,prices:[200,400,1000,1500])
        let incorrect=DemonicMahjongTalents.Row(id:200,level:4,maximum:4,cost:3000,prices:[200,400,1000,1500])
        try check(setTalent.packet=="talent:\(owner):200:4:0:10,200"&&unlockTalent.packet=="talent:\(owner):200:1:1:10,200","exact native ordinary talent packet")
        try check(setTalent.confirms(command:"talent_level",echoedOwner:owner,echoedID:"200",requested:4,actual:4,statusOwner:owner,rows:[otherTalent,maxTalent]),"actual runtime and cost confirmed")
        try check(!setTalent.confirms(command:"talent_level",echoedOwner:owner,echoedID:"200",requested:4,actual:4,statusOwner:owner,rows:[otherTalent,incorrect]),"wrong cumulative cost unconfirmed")
        try check(unlockTalent.confirms(command:"talent_unlock",echoedOwner:owner,echoedID:"200",requested:1,actual:4,statusOwner:owner,rows:[otherTalent,maxTalent]),"unlock never downgrades existing talent")
        let excessive=try DemonicMahjongTalents.Request(method:"set_talent_level",params:talentBinding.merging(["talent":.string("200"),"level":.integer(5)]){_,new in new})
        try check(!excessive.admits(owner:owner,rows:[otherTalent,currentTalent]),"actual native max not generic UI range")
        var talentPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongTalents.project(&talentPage,owner:owner,rows:[otherTalent,currentTalent],writable:true)
        try check(talentPage.controls["talentSubject"]?.choices?.count==2&&talentPage.controls["talentLevel"]?.variants?["200"]?.ceiling == .integer(4) &&
                  talentPage.controls["talentLevel"]?.variants?["10"]?.omitted == true &&
                  talentPage.controls["unlockTalent"]?.subjectActions?["200"]?.hidden == true,
                  "actual per-talent cap hides irrelevant level/unlock controls")
        try check(talentPage.controls["unlockTalent"]?.binding==talentBinding,"exact current talent roster")
        talentPage.connected=false
        DemonicMahjongTalents.project(&talentPage,owner:owner,rows:[otherTalent,maxTalent],writable:true)
        try check(talentPage.controls["setTalentLevel"]?.binding==nil,"detach retires talent authority")

        let difficultyBinding: BackendFields = ["profileOwner": .string(owner), "difficultyCount": .integer(21)]
        let difficulty = try DemonicMahjongDifficulty.Request(params: difficultyBinding.merging(["id": .string("12")]) { _, new in new })
        let beforeDifficulty = DemonicMahjongDifficulty.Status(count: 21, highest: 5, enabled: 6)
        let afterDifficulty = DemonicMahjongDifficulty.Status(count: 21, highest: 11, enabled: 12)
        let alreadyDifficulty = DemonicMahjongDifficulty.Status(count: 21, highest: 15, enabled: 16)
        try check(difficulty.packet == "difficulty:\(owner):12:21" && difficulty.admits(owner: owner, status: beforeDifficulty), "current actual difficulty catalog")
        try check(difficulty.confirms(command: "difficulty", echoedOwner: owner, requested: 12, actual: 12, statusOwner: owner, status: afterDifficulty), "actual selected difficulty enabled")
        try check(difficulty.confirms(command: "difficulty", echoedOwner: owner, requested: 12, actual: 16, statusOwner: owner, status: alreadyDifficulty), "unlock never downgrades an existing eligible difficulty")
        try check(!difficulty.confirms(command: "difficulty", echoedOwner: owner, requested: 12, actual: 6, statusOwner: owner, status: beforeDifficulty), "only real enabled max confirms request")
        try check(!difficulty.admits(owner: owner, status: .init(count: 20, highest: 11, enabled: 12)), "catalog replacement retires selection authority")
        var difficultyPage = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongDifficulty.project(&difficultyPage, owner: owner, status: beforeDifficulty, writable: true)
        try check(difficultyPage.controls["unlockDifficultyChoice"]?.choices?.count == 21 &&
                  difficultyPage.controls["unlockDifficultyChoice"]?.selected == .string("7") &&
                  difficultyPage.controls["unlockDifficulty"]?.binding == difficultyBinding, "actual next locked difficulty preselection")
        difficultyPage.connected = false
        DemonicMahjongDifficulty.project(&difficultyPage, owner: owner, status: afterDifficulty, writable: true)
        try check(difficultyPage.controls["unlockDifficulty"]?.binding == nil, "detach retires difficulty authority")

        // Upper witness from every distinct installed localized item ID,
        // using its longest actual term and full discovered/eligible lists.
        let module=WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let namesURL=module.appendingPathComponent("evidence/0.2.75-26865333/item_name_terms.json")
        let actualNames=try JSONDecoder().decode(DemonicMahjongInventory.NameTerms.self,from:Data(contentsOf:namesURL))
        func fullCatalog(prefix:String,eligibility:Bool)->Catalog {
            var terms=[String:String]()
            for key in actualNames.keys where key.hasPrefix(prefix+"/Individual/"){
                let tail=key.dropFirst((prefix+"/Individual/").count)
                let id=String(tail.split(separator:"_").first!)
                if Int32(id) != nil&&(terms[id]?.count ?? 0)<key.count{terms[id]=key}
            }
            let ids=terms.keys.compactMap(Int32.init).sorted()
            return .init(catalog:ids,discovered:ids,terms:terms,eligibility:eligibility ? .init(catalog:ids,unlocked:ids):nil)
        }
        let allSpirit=fullCatalog(prefix:"LingYong",eligibility:true)
        let allRelic=fullCatalog(prefix:"Relic",eligibility:true)
        let allOffering=fullCatalog(prefix:"Offering",eligibility:false)
        let locale=try JSONSerialization.jsonObject(with:Data(contentsOf:module.appendingPathComponent("presentation/Localization/demonic_mahjong.en.json"))) as! [String:Any]
        let localization=locale["entries"] as? [String:String] ?? locale["strings"] as? [String:String] ?? [:]
        let tileIDs=localization.keys.compactMap{key -> Int32? in
            let prefix="demonicMahjong.tileCollection."
            return key.hasPrefix(prefix) ? Int32(key.dropFirst(prefix.count)):nil
        }.sorted()
        try check(!tileIDs.isEmpty,"actual installed tile terms included")
        let tileTerms=Dictionary(uniqueKeysWithValues:tileIDs.map{(String($0),"BaoLing/Individual/\($0)/Name")})
        let allTile=Catalog(catalog:tileIDs,discovered:tileIDs,terms:tileTerms)
        let full=Collections(spirit:allSpirit,relic:allRelic,offering:allOffering,tile:allTile)
        let encoder=JSONEncoder();encoder.outputFormatting=[.withoutEscapingSlashes]
        let fullBytes=try encoder.encode(full).count
        try check([allSpirit,allRelic,allOffering,allTile].allSatisfy(\.consistent)&&fullBytes<=98304,"full installed catalog fits 96KiB native collection field")
        print("mahjong_full_collection_bound_bytes=\(fullBytes)")
        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: true)
        try check(page.controls["merit"]?.value == .integer(500) && page.controls["essence"]?.value == .integer(9), "two native Int32 readings")
        try check(page.controls["merit"]?.binding == ["profileOwner": .string(owner)] && page.controls["essence"]?.issue == nil, "current owner enables both edits")
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: false)
        try check(page.controls["merit"]?.value == .integer(500) && page.controls["merit"]?.binding == nil && page.controls["merit"]?.issue != nil, "read-only profile is not mutation authority")
        page.connected = false
        DemonicMahjongProgression.project(&page, owner: owner, balances: balances, writable: true)
        try check(page.controls["merit"]?.value == nil && page.controls["merit"]?.binding == nil, "detached read cannot retain stale owner")
    }
}
