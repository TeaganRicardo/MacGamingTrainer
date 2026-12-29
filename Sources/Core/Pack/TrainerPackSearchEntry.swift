import Foundation

/// Ordered discovery metadata from the actual declaration. Native admission is
/// supplied by the page's model, never by the search query or presentation.
struct TrainerPackSearchEntry {
    enum Source {
        case metric(GamePackWorkbench.Metric)
        case maximum(GamePackWorkbench.Metric.MaximumEdit)
        case row(GamePackWorkbench.Row)
        case multiplier(GamePackWorkbench.Multiplier)
        case paired(GamePackWorkbench.PairedAction)
        case resource(GamePackWorkbench.ResourceEditor)
        case navigation
    }
    let section: GamePackWorkbench.Section
    let id: String
    let title: String
    let icon: String
    let keys: [String]
    let source: Source

    struct ResourceMatch {
        let section: GamePackWorkbench.Section
        let editor: GamePackWorkbench.ResourceEditor
        let item: GamePackWorkbench.ResourceCatalog.Item

        // Length-prefix the editor to distinguish identities even when item IDs contain punctuation.
        var id: String { "resource.\(editor.id.utf8.count):\(editor.id)\(item.id)" }
    }

    static func resources(_ query: String, workbench: GamePackWorkbench,
                          catalog: (GamePackWorkbench.ResourceEditor) -> GamePackWorkbench.ResourceCatalog?,
                          resolving: (String) -> [String]) -> [ResourceMatch] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return workbench.sections.flatMap { section in
            section.groups.flatMap { group -> [ResourceMatch] in
                guard case .resourceEditor(let editor) = group, let inventory = catalog(editor) else { return [] }
                var items = inventory.items
                if searching {
                    // Every item in this editor shares these bilingual aliases.
                    let aliases = resolving(editor.title) + resolving(section.title)
                    items = TrainerWorkbenchSearch.matches(query, entries: items) { $0.searchTerms + aliases }
                }
                return items.map { .init(section: section, editor: editor, item: $0) }
            }
        }
    }

    static func matches(_ query: String, workbench: GamePackWorkbench,
                        resolving: (String) -> [String]) -> [Self] {
        func entry(_ section: GamePackWorkbench.Section, _ id: String, _ title: String, _ help: String?,
                   _ terms: [String], _ icon: String, _ source: Source) -> Self {
            .init(section:section,id:id,title:title,icon:icon,keys:[title,section.title] + (help.map{[$0]} ?? []) + terms,source:source)
        }
        func row(_ section: GamePackWorkbench.Section, _ row: GamePackWorkbench.Row) -> Self {
            var terms = row.searchTerms
            switch row.kind {
            case .speed:
                terms += ["host.hotkeys.decreaseGameSpeed", "host.hotkeys.increaseGameSpeed"]
            case .action(let button, _) where button != row.title:
                terms.append(button)
            default:
                break
            }
            return entry(section, row.id, row.title, row.help, terms, row.icon, .row(row))
        }
        var entries: [Self] = []
        for section in workbench.sections {
            for group in section.groups {
                switch group {
                case .metrics(let metrics, _, _):
                    for metric in metrics {
                        entries.append(entry(section,metric.id,metric.title,metric.help,metric.searchTerms,metric.icon,.metric(metric)))
                        if let maximum = metric.maximumEdit, let title = maximum.title {
                            entries.append(entry(section,maximum.id,title,maximum.help,maximum.searchTerms,metric.icon,.maximum(maximum)))
                        }
                    }
                case .rows(let rows):
                    for item in rows {
                        entries.append(row(section,item))
                        entries += (item.options ?? []).map { row(section,$0) }
                        if let multiplier = item.multiplier, let title = multiplier.title {
                            entries.append(entry(section,multiplier.id,title,multiplier.help,multiplier.searchTerms,item.icon,.multiplier(multiplier)))
                        }
                        if let paired = item.pairedAction {
                            entries.append(entry(section,paired.id,paired.shortcutTitle ?? item.title,paired.help,[paired.button],item.icon,.paired(paired)))
                        }
                    }
                case .acquisition(let item): entries.append(row(section,item))
                case .resourceEditor(let editor):
                    entries.append(entry(section,editor.id,editor.title,nil,[],editor.icon,.resource(editor)))
                case .editor(let editor):
                    entries.append(entry(section,editor.id,editor.title,nil,editor.searchTerms,editor.icon,.navigation))
                    entries += editor.inputs.map { entry(section,$0.id,$0.title,nil,[],editor.icon,.navigation) }
                    entries += editor.rows.map { row(section,$0) }
                case .management: break
                }
            }
        }
        guard !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return entries }
        return TrainerWorkbenchSearch.matches(query,entries:entries) { $0.keys.flatMap(resolving) }
    }
}

extension GamePackWorkbench.ResourceCatalog.Item {
    var searchTerms: [String] {
        [id] + Array(names.values) + params.values.map { value in
            switch value {
            case .string(let value): value
            case .integer(let value): String(value)
            case .bool(let value): String(value)
            }
        }
    }
}
