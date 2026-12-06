import XCTest
@testable import RemoteDeskAgentLib

final class AgentStubTests: XCTestCase {
    func testAgentLibModuleVersion() {
        XCTAssertFalse(RemoteDeskAgentLibModule.version.isEmpty)
    }
}
