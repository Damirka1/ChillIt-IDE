import Foundation

public struct OPProjectTreeRow: Sendable, Equatable {
    public let project: OPChoice
    public let depth: Int
    public let hasChildren: Bool
    public let isExpanded: Bool
    public let isFavorite: Bool
    public let isPinnedSection: Bool
}

public enum OPProjectTree {
    public static func build(projects: [OPChoice], favorites: Set<Int>, expanded: Set<Int>, query: String) -> [OPProjectTreeRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !trimmed.isEmpty {
            let needle = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
            return sorted.compactMap { p in
                guard p.name.lowercased().contains(trimmed) || String(p.id) == needle else { return nil }
                return OPProjectTreeRow(project: p, depth: 0, hasChildren: false, isExpanded: false,
                                        isFavorite: favorites.contains(p.id), isPinnedSection: false)
            }
        }
        var rows: [OPProjectTreeRow] = []
        let favs = sorted.filter { favorites.contains($0.id) }
        for p in favs {
            rows.append(OPProjectTreeRow(project: p, depth: 0, hasChildren: false, isExpanded: false,
                                         isFavorite: true, isPinnedSection: true))
        }
        let ids = Set(sorted.map(\.id))
        var childrenByParent: [Int?: [OPChoice]] = [:]
        for p in sorted {
            let parent = p.parentID.flatMap { ids.contains($0) && $0 != p.id ? $0 : nil }
            childrenByParent[parent, default: []].append(p)
        }
        var visited = Set<Int>()
        func markSubtree(_ id: Int) {
            for child in childrenByParent[id] ?? [] where visited.insert(child.id).inserted {
                markSubtree(child.id)
            }
        }
        func visit(_ parent: Int?, depth: Int) {
            for p in childrenByParent[parent] ?? [] {
                guard visited.insert(p.id).inserted else { continue }
                let hasKids = !(childrenByParent[p.id] ?? []).isEmpty
                let isExp = expanded.contains(p.id)
                rows.append(OPProjectTreeRow(project: p, depth: depth, hasChildren: hasKids,
                                             isExpanded: isExp, isFavorite: favorites.contains(p.id), isPinnedSection: false))
                if hasKids {
                    if isExp { visit(p.id, depth: depth + 1) }
                    else { markSubtree(p.id) }
                }
            }
        }
        visit(nil, depth: 0)
        // Safety fallback for cycles in parent links (nodes unreachable from any root)
        for p in sorted where !visited.contains(p.id) {
            rows.append(OPProjectTreeRow(project: p, depth: 0, hasChildren: false,
                                         isExpanded: false, isFavorite: favorites.contains(p.id), isPinnedSection: false))
        }
        return rows
    }
}

public struct OPDraftChange: Sendable, Equatable {
    public let key: String
    public let label: String
    public let before: String
    public let after: String
}

extension OPDraft {
    public var hasChanges: Bool { !changeSummary().isEmpty }

    public func changeSummary() -> [OPDraftChange] {
        var result: [OPDraftChange] = []
        if task.subject != original.subject {
            result.append(OPDraftChange(key: "subject", label: L("Subject"), before: original.subject, after: task.subject))
        }
        for key in OPTask.fields {
            let oldVal = original.links[key]?.name ?? ""
            let newVal = task.links[key]?.name ?? ""
            if original.links[key]?.id != task.links[key]?.id {
                result.append(OPDraftChange(key: key, label: fieldName(key).capitalized, before: oldVal, after: newVal))
            }
        }
        if task.due != original.due {
            result.append(OPDraftChange(key: "dueDate", label: L("Due date"), before: original.due, after: task.due))
        }
        for key in changes.keys.sorted() {
            let oldVal = originalText(key)
            let newVal = changes[key] ?? oldVal
            if newVal != oldVal {
                result.append(OPDraftChange(key: key, label: fieldName(key), before: oldVal, after: newVal))
            }
        }
        if task.details != original.details {
            let oldPreview = original.details.isEmpty ? "" : "\(original.details.count) chars"
            let newPreview = task.details.isEmpty ? "" : "\(task.details.count) chars"
            result.append(OPDraftChange(key: "description", label: L("Description"), before: oldPreview, after: newPreview))
        }
        return result
    }
}

public struct OPConflictField: Sendable, Equatable {
    public let key: String
    public let label: String
    public let baseValue: String
    public let serverValue: String
    public let localValue: String
    /// True when both server and local changed the field to different values.
    public let isTrueConflict: Bool
}

public struct OPConflict: Sendable {
    public let localDraft: OPDraft
    public let serverTask: OPTask
    public let fields: [OPConflictField]

    public init(localDraft: OPDraft, serverTask: OPTask) {
        self.localDraft = localDraft
        self.serverTask = serverTask
        let base = localDraft.original
        let local = localDraft.task
        let serverDraft = OPDraft(serverTask)
        var list: [OPConflictField] = []

        func check(_ key: String, _ label: String, baseVal: String, serverVal: String, localVal: String) {
            guard localVal != baseVal || serverVal != baseVal else { return }
            if localVal == serverVal { return }
            let bothChanged = (localVal != baseVal) && (serverVal != baseVal)
            list.append(OPConflictField(key: key, label: label, baseValue: baseVal,
                                        serverValue: serverVal, localValue: localVal, isTrueConflict: bothChanged))
        }

        check("subject", L("Subject"), baseVal: base.subject, serverVal: serverTask.subject, localVal: local.subject)
        for key in OPTask.fields {
            let b = base.links[key]?.name ?? ""
            let s = serverTask.links[key]?.name ?? ""
            let l = local.links[key]?.name ?? ""
            if base.links[key]?.id != local.links[key]?.id || base.links[key]?.id != serverTask.links[key]?.id {
                if local.links[key]?.id != serverTask.links[key]?.id {
                    let both = (base.links[key]?.id != local.links[key]?.id) && (base.links[key]?.id != serverTask.links[key]?.id)
                    list.append(OPConflictField(key: key, label: localDraft.fieldName(key).capitalized,
                                                baseValue: b, serverValue: s, localValue: l, isTrueConflict: both))
                }
            }
        }
        check("dueDate", L("Due date"), baseVal: base.due, serverVal: serverTask.due, localVal: local.due)
        check("description", L("Description"), baseVal: base.details, serverVal: serverTask.details, localVal: local.details)

        let extraKeys = Set(localDraft.changes.keys)
        for key in extraKeys.sorted() {
            let b = localDraft.originalText(key)
            let s = serverDraft.originalText(key)
            let l = localDraft.text(key)
            check(key, localDraft.fieldName(key), baseVal: b, serverVal: s, localVal: l)
        }
        self.fields = list
    }

    /// Builds a new draft anchored on the fresh `serverTask` (with its up-to-date `lockVersion`),
    /// applying the user's local value for every key in `useLocal` and keeping the server's value for all others.
    public func resolve(useLocal: Set<String>) -> OPDraft {
        var merged = OPDraft(serverTask)
        merged.choices = localDraft.choices
        merged.writable = localDraft.writable
        merged.schema = localDraft.schema
        merged.defaults = localDraft.defaults

        if useLocal.contains("subject") { merged.task.subject = localDraft.task.subject }
        if useLocal.contains("description") { merged.task.details = localDraft.task.details }
        if useLocal.contains("dueDate") { merged.task.due = localDraft.task.due }
        for key in OPTask.fields where useLocal.contains(key) {
            merged.task.links[key] = localDraft.task.links[key]
        }
        for (key, value) in localDraft.changes where useLocal.contains(key) {
            merged.changes[key] = value
        }
        return merged
    }
}

public enum OPTaskListEntry: Sendable {
    case groupHeader(project: OPChoice, count: Int)
    case task(OPTask)
}

public enum OPTaskGrouping {
    public static func entries(from items: [OPTask], grouped: Bool) -> [OPTaskListEntry] {
        guard grouped else { return items.map(OPTaskListEntry.task) }
        var result: [OPTaskListEntry] = []
        var i = 0
        while i < items.count {
            let project = items[i].project
            var j = i
            while j < items.count && items[j].project.id == project.id { j += 1 }
            result.append(.groupHeader(project: project, count: j - i))
            for k in i..<j { result.append(.task(items[k])) }
            i = j
        }
        return result
    }
}
