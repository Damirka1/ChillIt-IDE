import Foundation

public struct OPActivity: Sendable, Equatable {
    public let id: Int
    public internal(set) var author: String
    /// The user behind the change; activities often link the user without a title.
    public let authorID: Int?
    public let createdAt: String
    public let comment: String
    public let details: [String]

    public init(id: Int, author: String, authorID: Int? = nil, createdAt: String, comment: String, details: [String]) {
        self.id = id
        self.author = author
        self.authorID = authorID
        self.createdAt = createdAt
        self.comment = comment
        self.details = details
    }

    init?(_ json: JSONValue) {
        guard let id = json["id"]?.intValue else { return nil }
        let user = json["_links"]?["user"]
        let userID = user?["href"]?.stringValue?.split(separator: "/").last.flatMap { Int($0) }
        // No linked user at all means OpenProject itself made the change.
        let author = user?["title"]?.stringValue ?? (userID == nil ? L("System") : "")
        let rawDate = json["createdAt"]?.stringValue ?? ""
        let formattedDate = Self.formatDate(rawDate)
        let comment = json["comment"]?["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawDetails = json["details"]?.arrayValue ?? []
        let details: [String] = rawDetails.compactMap { item in
            let text = item["raw"]?.stringValue ?? Self.stripHTML(item["html"]?.stringValue ?? "")
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        guard !comment.isEmpty || !details.isEmpty else { return nil }
        self.init(id: id, author: author, authorID: userID, createdAt: formattedDate, comment: comment, details: details)
    }

    static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        let noTags = html.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return noTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func format(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "dd.MM.yyyy HH:mm"
        fmt.timeZone = LocalTimeZone.resolved
        return fmt.string(from: date)
    }

    static func formatDate(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        if let date = parsed { return format(date) }
        return raw.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: "")
    }
}

public struct OPAttachment: Sendable, Equatable {
    public let id: Int
    public let fileName: String
    public let fileSize: Int
    public let contentType: String
    public let author: String
    public let createdAt: String
    public let downloadHref: String

    public init(id: Int, fileName: String, fileSize: Int, contentType: String, author: String, createdAt: String, downloadHref: String) {
        self.id = id
        self.fileName = fileName
        self.fileSize = fileSize
        self.contentType = contentType
        self.author = author
        self.createdAt = createdAt
        self.downloadHref = downloadHref
    }

    init?(_ json: JSONValue) {
        guard let id = json["id"]?.intValue, let name = json["fileName"]?.stringValue else { return nil }
        let size = json["fileSize"]?.intValue ?? 0
        let mime = json["contentType"]?.stringValue ?? ""
        let author = json["_links"]?["author"]?["title"]?.stringValue ?? ""
        let created = OPActivity.formatDate(json["createdAt"]?.stringValue ?? "")
        let href = json["_links"]?["downloadLocation"]?["href"]?.stringValue ?? "/api/v3/attachments/\(id)/content"
        self.init(id: id, fileName: name, fileSize: size, contentType: mime, author: author, createdAt: created, downloadHref: href)
    }

    public var formattedSize: String {
        if fileSize < 1024 { return "\(fileSize) B" }
        if fileSize < 1024 * 1024 { return String(format: "%.1f KB", Double(fileSize) / 1024.0) }
        return String(format: "%.1f MB", Double(fileSize) / (1024.0 * 1024.0))
    }
}

public struct OPRelation: Sendable, Equatable {
    public let kind: String
    public let targetID: Int
    public let targetTitle: String

    public init(kind: String, targetID: Int, targetTitle: String) {
        self.kind = kind
        self.targetID = targetID
        self.targetTitle = targetTitle
    }
}

public struct OPTaskExtras: Sendable {
    public var activities: [OPActivity] = []
    public var attachments: [OPAttachment] = []
    public var relations: [OPRelation] = []
    public init(activities: [OPActivity] = [], attachments: [OPAttachment] = [], relations: [OPRelation] = []) {
        self.activities = activities
        self.attachments = attachments
        self.relations = relations
    }
}

public struct OPFilterCatalog: Sendable {
    public var statuses: [OPChoice] = []
    public var types: [OPChoice] = []
    public var priorities: [OPChoice] = []
    public init(statuses: [OPChoice] = [], types: [OPChoice] = [], priorities: [OPChoice] = []) {
        self.statuses = statuses
        self.types = types
        self.priorities = priorities
    }
}

extension OpenProjectClient {
    public func filterCatalog() async -> OPFilterCatalog {
        async let statusesResp = try? api("statuses")
        async let typesResp = try? api("types")
        async let prioritiesResp = try? api("priorities")
        let s = (await statusesResp)?["_embedded"]?["elements"]?.arrayValue?.compactMap(OPChoice.init) ?? []
        let t = (await typesResp)?["_embedded"]?["elements"]?.arrayValue?.compactMap(OPChoice.init) ?? []
        let p = (await prioritiesResp)?["_embedded"]?["elements"]?.arrayValue?.compactMap(OPChoice.init) ?? []
        return OPFilterCatalog(statuses: s, types: t, priorities: p)
    }

    public func taskExtras(_ id: Int, task: OPTask) async -> OPTaskExtras {
        guard id > 0 else { return OPTaskExtras() }
        async let actResp = try? api("work_packages/\(id)/activities")
        async let attResp = try? api("work_packages/\(id)/attachments")
        // `work_packages/:id/relations` only redirects here since OpenProject 16, and redirects are refused.
        async let relResp = try? api("relations", query: [
            "filters": #"[{"involved":{"operator":"=","values":["\#(id)"]}}]"#, "pageSize": "100"
        ])

        let acts = await namingAuthors((await actResp)?["_embedded"]?["elements"]?.arrayValue?.compactMap(OPActivity.init) ?? [])
        let atts = (await attResp)?["_embedded"]?["elements"]?.arrayValue?.compactMap(OPAttachment.init) ?? []

        var rels: [OPRelation] = []
        if let parent = task.properties["parent"],
           let href = parent["href"]?.stringValue,
           let last = href.split(separator: "/").last, let pid = Int(last) {
            rels.append(OPRelation(kind: "Parent", targetID: pid, targetTitle: parent["title"]?.stringValue ?? "#\(pid)"))
        }
        if let children = task.properties["children"]?.arrayValue {
            for child in children {
                if let href = child["href"]?.stringValue, let last = href.split(separator: "/").last, let cid = Int(last) {
                    rels.append(OPRelation(kind: "Child", targetID: cid, targetTitle: child["title"]?.stringValue ?? "#\(cid)"))
                }
            }
        }
        for rel in (await relResp)?["_embedded"]?["elements"]?.arrayValue ?? [] {
            let fromHref = rel["_links"]?["from"]?["href"]?.stringValue ?? ""
            let toHref = rel["_links"]?["to"]?["href"]?.stringValue ?? ""
            let fromID = fromHref.split(separator: "/").last.flatMap { Int($0) }
            let toID = toHref.split(separator: "/").last.flatMap { Int($0) }
            // Seen from the other task, "follows" is "precedes".
            let name = (fromID == id ? rel["name"] : rel["reverseType"]) ?? rel["type"]
            let kind = (name?.stringValue ?? "relates").capitalized
            if fromID == id, let tid = toID {
                let title = rel["_links"]?["to"]?["title"]?.stringValue ?? "#\(tid)"
                rels.append(OPRelation(kind: kind, targetID: tid, targetTitle: title))
            } else if toID == id, let fid = fromID {
                let title = rel["_links"]?["from"]?["title"]?.stringValue ?? "#\(fid)"
                rels.append(OPRelation(kind: kind, targetID: fid, targetTitle: title))
            }
        }
        return OPTaskExtras(activities: acts, attachments: atts, relations: rels)
    }

    public func addComment(_ taskID: Int, text: String) async throws -> OPActivity {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OPError.invalid }
        let json = try await api("work_packages/\(taskID)/activities", method: "POST",
                                 payload: ["comment": ["raw": .string(trimmed)]], writing: true)
        guard let item = OPActivity(json) else { throw OPError.response }
        return await namingAuthors([item])[0]
    }

    /// Fills in author names the activity links only by ID: one request per user, cached
    /// for the session. A user the account may not see shows as "User #id".
    func namingAuthors(_ list: [OPActivity]) async -> [OPActivity] {
        let missing = Set(list.filter { $0.author.isEmpty }.compactMap(\.authorID)).subtracting(userNames.keys)
        await withTaskGroup(of: (Int, String?).self) { group in
            for id in missing {
                group.addTask { (id, try? await self.api("users/\(id)")["name"]?.stringValue) }
            }
            for await (id, name) in group { userNames[id] = name ?? L("User #\(id)") }
        }
        return list.map { item in
            guard item.author.isEmpty else { return item }
            var named = item
            named.author = item.authorID.flatMap { userNames[$0] } ?? L("System")
            return named
        }
    }
}
