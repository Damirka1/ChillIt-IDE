import Foundation
#if DEBUG
extension OPDraft {
    public static func sampleForCapture(creating: Bool = false) throws -> OPDraft {
        let task = try OPTask([
            "id":1842, "lockVersion":3, "subject":"Separate time tracking from absence records",
            "description":["raw":"## Architecture Overview\n\nSeparate time tracking from employee absence records.\n\n> [!TIP] Keep `employee_time_logs` strictly append-only for fast reporting.\n\n```mermaid\nflowchart LR\n    A([Client App]) --> B[API Gateway]\n    B --> C[(employee_time_logs)]\n    B --> D{Has Absence?}\n    D -->|Yes| E[(absences)]\n```\n\n### Definition of Done\n\n- [x] Create new `employee_time_logs` schema\n- [x] Migrate historical time entries\n- [ ] Isolate absence calculation service"],
            "startDate":"2026-12-09", "dueDate":"2026-12-18", "storyPoints":8,
            "percentageDone":60, "estimatedTime":"PT20H", "remainingTime":"PT8H", "spentTime":"PT12H",
            "createdAt":"2026-12-08T09:15:00Z", "updatedAt":"2026-12-15T08:40:00Z", "customField7":"Desktop 1.4",
            "_links":["project":["title":"ChillIt IDE","href":"/api/v3/projects/1"],
                      "author":["title":"Alex M."], "status":["title":"In progress","href":"/api/v3/statuses/2"],
                      "assignee":["title":"Tester","href":"/api/v3/users/2"],
                      "priority":["title":"High","href":"/api/v3/priorities/3"],
                      "type":["title":"Feature","href":"/api/v3/types/1"],
                      "parent":["title":"Account management","href":"/api/v3/work_packages/1780"]]
        ])
        var result = OPDraft(task)
        result.schema["customField7"] = ["name":"Release train","type":"String"]
        result.writable = ["subject","description","dueDate","startDate","storyPoints","percentageDone","estimatedTime","remainingTime","customField7"]
        for (key, option) in task.links { result.choices[key] = [option] }
        if creating {
            var creation = OPDraft(OPTask(project: task.project))
            creation.task.links = task.links
            creation.writable = result.writable
            creation.choices = result.choices
            creation.schema = ["startDate":["type":"Date"], "storyPoints":["type":"Integer"],
                               "estimatedTime":["type":"Duration"], "percentageDone":["type":"Integer"]]
            return creation
        }
        return result
    }

    /// The same task before anyone started it.
    public static func sampleToStart() throws -> OPDraft {
        let sample = try sampleForCapture()
        var task = sample.original
        task.links["status"] = OPChoice(1, "New")
        var draft = OPDraft(task)
        draft.schema = sample.schema
        draft.choices = sample.choices
        draft.choices["status"] = [OPChoice(1, "New"), OPChoice(2, "In progress")]
        draft.writable = sample.writable.union(["status"])
        return draft
    }

    public static func sampleExtrasForCapture() -> OPTaskExtras {
        OPTaskExtras(
            activities: [
                OPActivity(id: 1, author: "Sam R.", createdAt: "14.12.2026 09:20",
                           comment: "Отделил таблицу employee_time_logs от пропусков, миграция готова.",
                           details: ["Статус изменено с Новое на В процессе", "% завершения изменено с 0% на 60%"]),
                OPActivity(id: 2, author: "Anna K.", createdAt: "14.12.2026 17:12",
                           comment: "",
                           details: ["Дата окончания изменено с 2026-12-15 на 2026-12-18", "Приоритет изменено с Обычное на Высокий"]),
                OPActivity(id: 3, author: "Alex M.", createdAt: "15.12.2026 08:40",
                           comment: "Проверил схему — индексы по user_id + work_date выглядят отлично!",
                           details: ["Стори поинты изменено с 5 на 8"])
            ],
            attachments: [
                OPAttachment(id: 10, fileName: "schema-er-v2.png", fileSize: 184_320, contentType: "image/png",
                             author: "Sam R.", createdAt: "14.12.2026 09:22", downloadHref: "/api/v3/attachments/10/content"),
                OPAttachment(id: 11, fileName: "migration-plan.sql", fileSize: 6_420, contentType: "text/plain",
                             author: "Alex M.", createdAt: "15.12.2026 08:35", downloadHref: "/api/v3/attachments/11/content")
            ],
            relations: [
                OPRelation(kind: "Parent", targetID: 1780, targetTitle: "Рефакторинг учёта рабочего времени"),
                OPRelation(kind: "Blocks", targetID: 1860, targetTitle: "Обновить отчётность по табелям")
            ]
        )
    }

    public static func sampleListForCapture() throws -> (projects: [OPChoice], page: OPPage, conflict: OPConflict) {
        let projects = [
            OPChoice(1, "Platform"),
            OPChoice(2, "Backend API", parentID: 1),
            OPChoice(3, "Auth & SSO", parentID: 2),
            OPChoice(4, "Analytics"),
            OPChoice(5, "Mobile")
        ]
        let t1 = try OPTask([
            "id": 1842, "lockVersion": 3, "subject": "Show signed-in profile in title bar",
            "startDate": "2026-12-09", "dueDate": "2026-12-18", "storyPoints": 5, "percentageDone": 60,
            "_links": ["project": ["title": "Platform", "href": "/api/v3/projects/1"],
                       "status": ["title": "In progress", "href": "/api/v3/statuses/2"],
                       "assignee": ["title": "Alex M.", "href": "/api/v3/users/2"],
                       "priority": ["title": "High", "href": "/api/v3/priorities/3"],
                       "type": ["title": "Feature", "href": "/api/v3/types/1"]]
        ])
        let t2 = try OPTask([
            "id": 1851, "lockVersion": 1, "subject": "Fix Keycloak refresh token race condition",
            "startDate": "2026-12-05", "dueDate": "2026-12-10", "storyPoints": 3, "percentageDone": 80,
            "_links": ["project": ["title": "Platform", "href": "/api/v3/projects/1"],
                       "status": ["title": "In review", "href": "/api/v3/statuses/3"],
                       "assignee": ["title": "Sam R.", "href": "/api/v3/users/3"],
                       "priority": ["title": "Urgent", "href": "/api/v3/priorities/4"],
                       "type": ["title": "Bug", "href": "/api/v3/types/2"]]
        ])
        let t3 = try OPTask([
            "id": 1860, "lockVersion": 2, "subject": "Index work package descriptions for instant search",
            "startDate": "2026-12-14", "dueDate": "2026-12-22", "storyPoints": 8, "percentageDone": 0,
            "_links": ["project": ["title": "Backend API", "href": "/api/v3/projects/2"],
                       "status": ["title": "New", "href": "/api/v3/statuses/1"],
                       "priority": ["title": "Normal", "href": "/api/v3/priorities/2"],
                       "type": ["title": "Task", "href": "/api/v3/types/3"]]
        ])
        let t4 = try OPTask([
            "id": 1770, "lockVersion": 5, "subject": "Export weekly sprint velocity report to CSV",
            "startDate": "2026-12-01", "dueDate": "2026-12-21", "storyPoints": 2, "percentageDone": 100,
            "_links": ["project": ["title": "Analytics", "href": "/api/v3/projects/4"],
                       "status": ["title": "Closed", "href": "/api/v3/statuses/4"],
                       "assignee": ["title": "Irina Li", "href": "/api/v3/users/4"],
                       "priority": ["title": "Normal", "href": "/api/v3/priorities/2"],
                       "type": ["title": "Milestone", "href": "/api/v3/types/4"]]
        ])
        let serverTask = try OPTask([
            "id": 1842, "lockVersion": 4, "subject": "Show Keycloak profile badge in window bar", "dueDate": "2026-12-18",
            "_links": ["project": ["title": "Platform", "href": "/api/v3/projects/1"],
                       "status": ["title": "In review", "href": "/api/v3/statuses/3"],
                       "assignee": ["title": "I. Li", "href": "/api/v3/users/4"]]
        ])
        var localDraft = OPDraft(t1)
        localDraft.task.subject = "Show signed-in OpenProject avatar in title bar"
        localDraft.task.due = "2026-12-20"
        let conflict = OPConflict(localDraft: localDraft, serverTask: serverTask)
        return (projects, OPPage(items: [t1, t2, t3, t4], total: 4, size: 50), conflict)
    }
}
#endif

extension OPDraft {
    public static let planning = ["startDate", "date", "storyPoints", "estimatedTime", "remainingTime",
                                  "spentTime", "percentageDone", "duration", "scheduleManually"]
    public static let referenceFields = ["responsible", "version", "category", "parent", "author",
                                         "children", "ancestors", "budget", "sprint", "derivedAssignee"]
    public static let metadata = ["createdAt", "updatedAt", "derivedStartDate", "derivedDueDate",
                                  "derivedEstimatedTime", "derivedRemainingTime", "derivedPercentageDone",
                                  "derivedStoryPoints", "derivedDuration"]
    private static let labels = [
        "assignee": "Assignee", "startDate": "Start date", "date": "Milestone date", "storyPoints": "Story points",
        "estimatedTime": "Estimated work", "remainingTime": "Remaining work", "spentTime": "Time spent",
        "percentageDone": "Progress (%)", "duration": "Duration", "scheduleManually": "Manual scheduling",
        "createdAt": "Created", "updatedAt": "Last updated", "responsible": "Accountable",
        "parent": "Parent task", "version": "Version", "author": "Author", "category": "Category"
    ]

    mutating func applySchema(_ form: JSONValue) {
        schema = form["schema"]?.objectValue ?? [:]
        defaults = [:]
        if original.id == 0 {
            let payload = form["payload"]
            for key in schema.keys {
                defaults[key] = payload?[key] ?? payload?["_links"]?[key]
            }
        }
        changes = changes.filter { schema[$0.key]?["writable"]?.boolValue == true }
    }

    public var extraKeys: [String] {
        let excluded = Set(OPTask.fields + ["id","subject","description","dueDate","project","lockVersion","schema","customFields","displayId","position","readonly","_type","_links","_embedded"])
        return Set(original.properties.keys).union(schema.keys).subtracting(excluded).filter {
            !$0.hasPrefix("_") && (original.properties[$0] != nil || schema[$0]?["type"] != nil)
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func fieldName(_ key: String) -> String {
        schema[key]?["name"]?.stringValue ?? Self.labels[key].map(Localization.text) ?? key
    }

    public func required(_ key: String) -> Bool { schema[key]?["required"]?.boolValue == true }

    public func kind(_ key: String) -> String {
        if let type = schema[key]?["type"]?.stringValue { return type }
        switch key {
        case "storyPoints", "percentageDone": return "Integer"
        case "startDate", "date": return "Date"
        case "estimatedTime", "remainingTime", "spentTime": return "Duration"
        default: return ""
        }
    }

    public func options(_ key: String) -> [(name: String, href: String)]? {
        guard !kind(key).hasPrefix("[]"), !kind(key).hasPrefix("Array"),
              let rows = schema[key]?["_embedded"]?["allowedValues"]?.arrayValue else { return nil }
        return rows.compactMap { value in
            guard let href = value["_links"]?["self"]?["href"]?.stringValue,
                  let name = value["name"]?.stringValue ?? value["value"]?.stringValue else { return nil }
            return (name, href)
        }
    }

    public func supportsEditing(_ key: String) -> Bool {
        guard writable.contains(key), !Self.metadata.contains(key) else { return false }
        if let values = options(key) {
            return !values.isEmpty && Set(values.map(\.name)).count == values.count
        }
        return ["Date", "Integer", "Float", "Decimal", "Duration", "Boolean", "String", "Formattable"].contains(kind(key))
    }

    public func originalText(_ key: String) -> String {
        func display(_ value: JSONValue) -> String {
            switch value {
            case .null: return ""
            case .string(let text): return text
            case .number, .bool: return String(decoding: value.encoded(), as: UTF8.self)
            case .array(let list): return list.map(display).filter { !$0.isEmpty }.joined(separator: ", ")
            case .object:
                let title = value["title"]?.stringValue ?? value["raw"]?.stringValue ?? value["name"]?.stringValue ?? ""
                if key == "parent", let part = value["href"]?.stringValue?.split(separator: "/").last {
                    return "#\(part)  \(title)"
                }
                return title
            }
        }
        let raw = display(original.properties[key] ?? defaults[key] ?? .null)
        if ["createdAt", "updatedAt"].contains(key) {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let parsed = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
            if let date = parsed {
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM-dd HH:mm"
                fmt.timeZone = LocalTimeZone.resolved
                return fmt.string(from: date)
            }
            return raw.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: "")
        }
        if raw.hasPrefix("PT"), kind(key) == "Duration" {
            return raw.dropFirst(2).lowercased().replacingOccurrences(of: "h", with: "h ").trimmingCharacters(in: .whitespaces)
        }
        return raw
    }

    public func text(_ key: String) -> String { changes[key] ?? originalText(key) }

    func encodedField(_ key: String, _ input: String) throws -> JSONValue {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            guard !required(key) else { throw OPError.invalid }
            return .null
        }
        switch kind(key) {
        case "Integer":
            guard let n = Int(text), let number = Double(exactly: n),
                  key != "percentageDone" || (0...100).contains(n),
                  key != "storyPoints" || n >= 0 else { throw OPError.invalid }
            return .number(number)
        case "Float", "Decimal":
            guard let n = Double(text.replacingOccurrences(of: ",", with: ".")), n.isFinite else { throw OPError.invalid }
            return .number(n)
        case "Boolean":
            guard let b = Bool(text) else { throw OPError.invalid }
            return .bool(b)
        case "Duration":
            if text.hasPrefix("P") { return .string(text) }
            let units = text.uppercased().replacingOccurrences(of: " ", with: "")
            guard !units.isEmpty, units.range(of: #"^(?:[0-9]+H)?(?:[0-9]+M)?(?:[0-9]+S)?$"#, options: .regularExpression) != nil
            else { throw OPError.invalid }
            return .string("PT" + units)
        case "Date":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            guard let date = formatter.date(from: text), formatter.string(from: date) == text else { throw OPError.invalid }
            return .string(text)
        case "Formattable": return ["format":"markdown", "raw":.string(input)]
        case "String": return .string(input)
        default: throw OPError.forbidden
        }
    }
}
