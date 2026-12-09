import ChillItCore
import Dispatch
import Foundation
import Synchronization

final class WorkspaceIO: Sendable {
    enum Completion: Sendable {
        case opened(Int, Result<WorkspaceItem, any Error>)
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
