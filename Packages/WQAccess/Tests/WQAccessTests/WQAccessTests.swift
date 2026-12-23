import Foundation
import Testing
import WQAccess

@Suite("WQAccess")
struct WQAccessTests {
    @Test("hotd0g path support canonicalizes /var and rejects system paths")
    func hotdogPathSupportCanonicalization() {
        #expect(wq_hotdog_supports("/var/mobile/Library/Carrier Bundles/BundleLinks"))
        #expect(wq_hotdog_supports("/private/var/mobile/Library/Carrier Bundles/BundleLinks"))
        #expect(!wq_hotdog_supports("/System/Library/Carrier Bundles/iPhone"))
        #expect(!wq_hotdog_supports(""))
    }

    @Test("hotd0g reset clears persisted carrier bookmark and invalid carrier rejection logs details")
    func carrierStateBaselineAndReset() {
        UserDefaults.standard.set(Data([0x01, 0x02]), forKey: "WQHotdogCarrierBookmark.v1")
        wq_hotdog_reset()
        #expect(UserDefaults.standard.data(forKey: "WQHotdogCarrierBookmark.v1") == nil)
        #expect(wq_hotdog_carrier_state() == .missing)
        #expect(!wq_hotdog_status().isEmpty)
        #expect(!wq_hotdog_set_carrier_url(URL(fileURLWithPath: "/System")))
        #expect(wq_log_text().contains("hotdog:"))
    }

    @Test("wq_reset_access_cache reports missing App Group cleanly on host")
    func resetAccessCacheWithoutAppGroup() {
        wq_clear_grants()
        var errorText: NSString?
        #expect(!wq_reset_access_cache(&errorText))
        #expect(errorText != nil)
    }
}
