import XCTest
@testable import Threading

final class IOSInstallGuideTests: XCTestCase {
    func testShippingHelperAndGuideAreDiscoverableAndDoNotPublishOnRead() throws {
        let definition = try XCTUnwrap(MCPBuiltInToolRegistry.descriptor(for: .iosInstallGuide))
        XCTAssertEqual(definition.definition.name, "ios_install_guide")
        XCTAssertEqual(definition.groupID, "simulator")
        XCTAssertTrue(definition.annotations.readOnlyHint)
        XCTAssertFalse(MCPRemoteSessionToolScope.reaches(.iosInstallGuide))
        let result = IOSInstallGuide.result()
        XCTAssertFalse(result.isError)
        XCTAssertTrue(result.text.contains("--device-udid"))
        XCTAssertTrue(result.text.contains("install_url verbatim"))
        XCTAssertTrue(result.text.contains("stop --state-dir"))
        XCTAssertNotNil(Bundle.main.url(forResource: "ios_app_install", withExtension: "py"))
    }
}
