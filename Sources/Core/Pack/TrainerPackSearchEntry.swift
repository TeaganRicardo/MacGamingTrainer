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

    static func matches(_ query: String, workbench: GamePackWorkbench,
                        resolving: (String) -> [String]) -> [Self] {
        func entry(_ section: GamePackWorkbench.Section, _ id: String, _ title: String, _ help: String?,
                   _ terms: [String], _ icon: String, _ source: Source) -> Self {
            .init(section:section,id:id,title:title,icon:icon,keys:[title,section.title] + (help.map{[$0]} ?? []) + terms,source:source)
        }
        func row(_ section: GamePackWorkbench.Section, _ row: GamePackWorkbench.Row) -> Self {
            let speedAliases = row.kind == .speed ? ["host.hotkeys.decreaseGameSpeed","host.hotkeys.increaseGameSpeed"] : []
            return entry(section,row.id,row.title,row.help,row.searchTerms + speedAliases,row.icon,.row(row))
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
