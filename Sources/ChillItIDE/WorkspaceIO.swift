import ChillItCore
import Dispatch
import Foundation
import Synchronization

final class WorkspaceIO: Sendable {
    enum Completion: Sendable {
        case opened(Int, Result<WorkspaceItem, any Error>)
        /// A folder's entries for the project tree; `asRoot` makes it the workspace folder.
        case listed(URL, Result<[WorkspaceEntry], any Error>, asRoot: Bool)
        case saved(String, Result<WorkspaceDocument, any Error>)
    }

    private let queue = DispatchQueue(label: "ChillItIDE.workspace")
    private let completions = Mutex<[Completion]>([])

    func open(_ url: URL, request: Int) {
        queue.async {
            let result = Result { try WorkspaceFiles.open(url) }
            self.completions.withLock { $0.append(.opened(request, result)) }
        }
    }

    func list(_ url: URL, asRoot: Bool) {
        queue.async {
            let result = Result { () throws -> [WorkspaceEntry] in
                guard case .directory(_, let entries) = try WorkspaceFiles.open(url) else {
                    throw WorkspaceFileError.unsupportedItem
                }
                return entries
            }
            self.completions.withLock { $0.append(.listed(url, result, asRoot: asRoot)) }
        }
    }

    func save(_ document: WorkspaceDocument, id: String, text: String) {
        queue.async {
            let result = Result { try document.save(text) }
            self.completions.withLock { $0.append(.saved(id, result)) }
        }
    }

    func drain() -> [Completion] {
        completions.withLock {
            let results = $0
            $0 = []
            return results
        }
    }
}
