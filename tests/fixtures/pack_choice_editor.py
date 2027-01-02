"""One real mounted Worker editor, shared with portable declaration tests."""
def declaration():
    inputs = [
        {"kind": "choice", "id": "editSource", "title": "referencePack.slot", "param": "source"},
        {"kind": "choice", "id": "editSubject", "title": "referencePack.slot", "param": "subject",
         "dependsOn": "editSource"},
        {"kind": "choice", "id": "editGrade", "title": "referencePack.quality", "param": "grade",
         "dependsOn": "editSubject", "retainChoice": True, "preference": "fixtureRarity"},
        {"kind": "number", "id": "editLevel", "title": "referencePack.level", "param": "level",
         "dependsOn": "editSubject", "optional": True,
         "count": {"minimum": 1, "maximum": 10}},
        {"kind": "choice", "id": "editMode", "title": "referencePack.quality", "param": "mode"},
    ]
    return {"kind": "editor", "editor": {
        "id": "editorFixture", "title": "referencePack.slot", "icon": "controls", "searchInput": "editSubject",
        "inputs": inputs,
        "actions": [
            {"id": "editorAcquire", "button": "referencePack.gold",
             "action": {"command": "set_value"}, "inputIDs": [item["id"] for item in inputs],
             "subject": "editSubject", "confirmAdjustment": "referencePack.health"},
            {"id": "editorRemove", "button": "referencePack.charm.remove",
             "action": {"command": "set_value"}, "inputIDs": ["editSource", "editSubject"],
             "subject": "editSubject", "destructive": True},
        ],
        "layout": {"header": ["editGrade", "editLevel"],
                   "rows": [["editSource", "editSubject", "editorAcquire"], ["editMode", "editorRemove"]]},
    }}


def worker_instrument(source):
    source = source.replace(
        "    private var learned: Set<String> = []",
        "    private var learned: Set<String> = []\n    private var editorEpoch: Int64 = 1\n    private var editorCalls: Int64 = 0\n    private var editorNarrowed = false",
        1,
    )
    anchor = '        controls["health"]?.ceiling'
    assert source.count(anchor) == 1
    controls = '''
        controls["editSource"] = .init(choices: [
            .init(id: "alpha", names: ["en": "Alpha", "zh-CN": "甲"], browsable: true),
            .init(id: "beta", names: ["en": "Beta", "zh-CN": "乙"], browsable: true)
        ], selected: .string("alpha"))
        controls["editSubject"] = .init(variants: [
            "alpha": .init(selected: .string("a"), choices: [
                .init(id: "a", names: ["en": "First owner", "zh-CN": "第一对象"], browsable: true),
                .init(id: "a2", names: ["en": "Other first source owner", "zh-CN": "同源对象"])
            ]),
            "beta": .init(choices: [.init(id: "b", names: ["en": "Second owner", "zh-CN": "第二对象"], browsable: true)])
        ])
        let common = WorkbenchState.Choice(id: "common", names: ["en": "Common", "zh-CN": "普通"])
        let rare = WorkbenchState.Choice(id: "rare", names: ["en": "Rare", "zh-CN": "稀有"])
        controls["editGrade"] = .init(variants: [
            "a": .init(value: .string("common"), selected: .string(editorNarrowed ? "common" : "rare"), choices: editorNarrowed ? [common] : [common, rare]),
            "b": .init(value: .string("common"), selected: .string("common"), choices: [common], inputEnabled: false)
        ], choiceOrder: ["common", "rare"])
        controls["editLevel"] = .init(variants: [
            "a": .init(value: .integer(1), selected: .integer(2), minimum: .integer(1), ceiling: .integer(5)),
            "a2": .init(value: .integer(1), selected: .integer(2), ceiling: .integer(5)),
            "b": .init(omitted: true)
        ])
        controls["editMode"] = .init(choices: [.init(id: "normal", names: ["en": "Normal", "zh-CN": "普通"])],
                                      selected: .string("normal"))
        controls["editorAcquire"] = .init(value: .integer(editorCalls), binding: ["editorEpoch": .integer(editorEpoch)],
                                          allowedSubjects: ["a", "b"])
        controls["editorRemove"] = .init(binding: ["editorEpoch": .integer(editorEpoch)], allowedSubjects: ["a"],
            subjectActions: ["a": .init(buttonNames: ["en": "Remove First", "zh-CN": "删除第一对象"]),
                             "b": .init(hidden: true)])
'''
    source = source.replace(anchor, controls + anchor, 1)
    anchor = "        case .status: break"
    assert source.count(anchor) == 1
    source = source.replace(anchor, '''
        case .editorAcquire, .editorRemove:
            guard params["editorEpoch"] == .integer(editorEpoch),
                  case .string(let subject)? = params["subject"],
                  case .string(let source)? = params["source"] else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            if command == .editorAcquire {
                guard params["mode"] == .string("normal") else { throw WorkerFailure.invalid("mode") }
                if subject == "a", source == "alpha" {
                    guard params["grade"] == .string("common") || params["grade"] == .string("rare"),
                          let level = params["level"]?.number, (1...5).contains(level) else { throw WorkerFailure.invalid("A values") }
                } else if subject == "b", source == "beta" {
                    guard params["grade"] == .string("common"), params["level"] == nil else { throw WorkerFailure.invalid("B values") }
                } else { throw WorkerFailure.invalid("wrong subject owner") }
            } else {
                guard subject == "a", source == "alpha", params["grade"] == nil, params["level"] == nil else {
                    throw WorkerFailure.invalid("remove owner")
                }
            }
            editorCalls += 1
        case .editorAdvance:
            editorEpoch += 1
        case .editorNarrow:
            editorNarrowed = true
        case .status: break''', 1)
    return source
