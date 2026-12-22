import WQAccess
import XCTest

final class WQAccessTests: XCTestCase {
    func testHotdogPathSupportCanonicalization() {
        XCTAssertTrue(wq_hotdog_supports("/var/mobile/Library/Carrier Bundles/BundleLinks"))
        XCTAssertTrue(wq_hotdog_supports("/private/var/mobile/Library/Carrier Bundles/BundleLinks"))
        XCTAssertFalse(wq_hotdog_supports("/System/Library/Carrier Bundles/iPhone"))
    }

    func testLogAndCarrierStateBaseline() {
        XCTAssertEqual(wq_hotdog_carrier_state(), .missing)
        XCTAssertFalse(wq_hotdog_status().isEmpty)
        XCTAssertNotNil(wq_log_text())
    }
}
