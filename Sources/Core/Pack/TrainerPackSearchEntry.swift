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

    static func resources(_ input: String, workbench: GamePackWorkbench, index: TrainerPackSearchIndex = .init(),
                          catalog: (GamePackWorkbench.ResourceEditor) -> GamePackWorkbench.ResourceCatalog?,
                          resolving: (String) -> [String]) -> [ResourceMatch] {
        let query = TrainerWorkbenchSearch.Query(catalog: input)
        return workbench.sections.flatMap { section in
            section.groups.flatMap { group -> [ResourceMatch] in
                guard case .resourceEditor(let editor) = group else { return [] }
                let items = index.items(matching: query, editorID: editor.id, catalog: catalog(editor)) {
                    resolving(editor.title) + resolving(section.title)
                }
                return items.map { .init(section: section, editor: editor, item: $0) }
            }
        }
    }

    static func matches(_ input: String, workbench: GamePackWorkbench, index: TrainerPackSearchIndex = .init(),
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
        let query = TrainerWorkbenchSearch.Query(catalog: input)
        if query.matchesAll { return entries }
        return entries.filter { query.matches(index.text(for: $0.id, terms: $0.keys.flatMap(resolving))) }
    }
}

/// Each model owns its folded text. Resolve module copy on every search so
/// replacing a resolver can update a label without changing a declaration ID.
final class TrainerPackSearchIndex {
    typealias Catalog = GamePackWorkbench.ResourceCatalog
    typealias Text = TrainerWorkbenchSearch.Text

    private var controls: [String: (terms: [String], text: Text)] = [:]
    private var directories: [String: (items: [Catalog.Item], texts: [Text])] = [:]

    fileprivate func text(for id: String, terms: [String]) -> Text {
        if let current = controls[id], current.terms == terms { return current.text }
        let text = Text(terms)
        controls[id] = (terms, text)
        return text
    }

    func items(matching query: TrainerWorkbenchSearch.Query, editorID: String, catalog: Catalog?,
               aliases: () -> [String] = { [] }) -> [Catalog.Item] {
        guard let catalog else { directories[editorID] = nil; return [] }
        let items = catalog.items
        // Unchanged arrays share storage. A replacement can reuse all IDs but
        // change the names, parameters, or order, including after reattachment.
        if let current = directories[editorID], current.items != items { directories[editorID] = nil }
        if query.matchesAll { return items }
        let remaining = query.excludingMatches(in: aliases())
        if remaining.matchesAll { return items }
        let texts: [Text]
        if let current = directories[editorID] {
            texts = current.texts
        } else {
            texts = items.map { Text($0.searchTerms) }
            directories[editorID] = (items, texts)
        }
        return items.indices.compactMap { remaining.matches(texts[$0]) ? items[$0] : nil }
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
