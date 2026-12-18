@testable import ChillItCore
import Foundation
import Testing

struct TemporaryPathTests {
    @Test func generatedInterfacesAreNotProjects() {
        func isTemporary(_ path: String) -> Bool { WorkspacePaths.isTemporary(URL(fileURLWithPath: path)) }
        #expect(isTemporary("/tmp/sourcekit-lsp/GeneratedInterfaces/839/Swift.swiftinterface"))
        #expect(!isTemporary("/Users/me/Projects/App"))
        #expect(!isTemporary("/tmp/fixture"))
        #if os(macOS)
        #expect(isTemporary("/var/folders"))
        #expect(isTemporary("/var/folders/78/x/T"))
        #endif
    }
}
