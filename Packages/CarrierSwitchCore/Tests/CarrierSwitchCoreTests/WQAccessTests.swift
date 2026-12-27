import Foundation
import Testing
import WQAccess

@Suite("WQAccess", .serialized)
struct WQAccessTests {
    @Test("hotd0g path support canonicalizes /var and rejects system paths")
    func hotdogPathSupportCanonicalization() {
        #expect(wq_hotdog_supports("/var/mobile/Library/Carrier Bundles/BundleLinks"))
        #expect(wq_hotdog_supports("/private/var/mobile/Library/Carrier Bundles/BundleLinks"))
        #expect(!wq_hotdog_supports("/System/Library/Carrier Bundles/iPhone"))
        #expect(!wq_hotdog_supports(""))
    }

    @Test("hotd0g reset clears persisted carrier bookmark and rejects invalid carrier URLs")
    func carrierStateBaselineAndReset() {
        let key = "WQHotdogCarrierBookmark.v1"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }

        UserDefaults.standard.set(Data([0x01, 0x02]), forKey: key)
        wq_hotdog_reset()
        #expect(UserDefaults.standard.data(forKey: key) == nil)
        #expect(!wq_hotdog_set_carrier_url(URL(fileURLWithPath: "/System")))
    }

    @Test("wq_reset_access_cache reports missing App Group cleanly without entitlement")
    func resetAccessCacheWithoutAppGroup() {
        var errorText: NSString?
        #expect(!wq_reset_access_cache(&errorText))
        #expect(errorText != nil)
    }
}
