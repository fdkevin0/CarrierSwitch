#if DEBUG
    import Darwin
    import Foundation
    import WQAccess

    #if canImport(UIKit)
        import UIKit
    #endif

    enum UITestHarness {
        private static let tempPrefix = "CarrierSwitchUITest-"

        static var isRunningUnitTests: Bool {
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                && ProcessInfo.processInfo.environment[UITestLaunch.scenarioKey] == nil
        }

        @MainActor
        static func makeModelIfConfigured(
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> CarrierSwitchModel? {
            guard let raw = environment[UITestLaunch.scenarioKey],
                let scenario = UITestLaunch.Scenario(rawValue: raw),
                let tempRoot = POSIXPath(NSTemporaryDirectory())
            else {
                return nil
            }

            #if canImport(UIKit)
                UIView.setAnimationsEnabled(false)
            #endif

            let fm = FileManager.default
            let explicitRoot = environment[UITestLaunch.rootPathKey].flatMap(POSIXPath.init)
            if explicitRoot == nil {
                for item in (try? fm.contentsOfDirectory(atPath: tempRoot.rawValue)) ?? []
                where item.hasPrefix(tempPrefix) {
                    guard let dir = tempRoot.appending(item) else {
                        continue
                    }
                    if let linksDir = dir.appending("BundleLinks") {
                        chmod(linksDir.rawValue, mode_t(DirectoryMode.writable.rawValue))
                    }
                    try? fm.removeItem(atPath: dir.rawValue)
                }
            }

            guard
                let root = explicitRoot ?? tempRoot.appending("\(tempPrefix)\(UUID().uuidString)"),
                let bundles = root.appending("Bundles"),
                let links = root.appending("BundleLinks")
            else {
                return nil
            }

            var paths: [CarrierTarget: POSIXPath] = [:]
            for target in CarrierTarget.allCases {
                if let bundlePath = bundles.appending(target.primaryBundleFileName) {
                    paths[target] = bundlePath
                }
            }
            for dir in [links] + Array(paths.values) {
                try? fm.createDirectory(atPath: dir.rawValue, withIntermediateDirectories: true)
            }

            let roots = paths.mapValues { [$0] }
            let engine = CarrierEngine(directory: links, grant: CarrierEngine.noGrant)
            let testSnapshot = AccessSnapshot(
                worseQueryAvailable: false,
                appGroup: nil,
                hotdogStatus: "ui-test",
                hotdogCarrierState: .missing,
                logTail: ""
            )

            if scenario == .needsAccess {
                chmod(links.rawValue, 0o000)
                let env = CarrierSwitchModel.Environment(
                    targetPaths: { roots[$0] ?? $0.defaultPaths },
                    detectDataSlot: { DataSlotDetection(slot: nil, source: "ui-test", detail: "no-access") },
                    deviceDescription: "UI-Test",
                    dataServiceIdentifier: { nil },
                    captureAccessSnapshot: { _ in testSnapshot },
                    setTransferFolder: { _ in false },
                    resetAccessCache: { .success(()) }
                )
                return CarrierSwitchModel(
                    engine: engine,
                    defaults: nil,
                    initialBackupRecords: [:],
                    environment: env
                )
            }

            guard let cmccPath = paths[.cmcc],
                let cmhkPath = paths[.cmhk],
                let ctmPath = paths[.ctm],
                let nonPublicPath = paths[.nonPublic]
            else {
                return nil
            }

            let linkAt: (String) -> String? = { links.appending($0)?.rawValue }
            let withBackups = environment[UITestLaunch.backupsKey] == "1"
            if let slot1Link = linkAt(CarrierPaths.carrier1), let slot2Link = linkAt(CarrierPaths.carrier2) {
                symlink((withBackups ? cmccPath : cmhkPath).rawValue, slot1Link)
                symlink(ctmPath.rawValue, slot2Link)
            }

            var records: [CarrierSlot: BackupRecord] = [:]
            if withBackups {
                let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
                let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
                let manual = "Carrier1Bundle.bundle.bak"
                if let newestPath = linkAt(newest) {
                    symlink(cmhkPath.rawValue, newestPath)
                }
                if let olderPath = linkAt(older) {
                    symlink(ctmPath.rawValue, olderPath)
                }
                if let manualPath = linkAt(manual) {
                    symlink(nonPublicPath.rawValue, manualPath)
                }
                records[.one] = BackupRecord(
                    name: newest,
                    originalDirectoryMode: .writable,
                    createdAt: Date(),
                    slot: .one
                )
            }

            let mode: DirectoryMode = environment[UITestLaunch.lockedKey] == "1" ? .locked : .writable
            chmod(links.rawValue, mode_t(mode.rawValue))

            let detected =
                environment[UITestLaunch.dataSlotKey]
                .flatMap(Int.init)
                .flatMap(CarrierSlot.init(rawValue:)) ?? .one
            let env = CarrierSwitchModel.Environment(
                targetPaths: { roots[$0] ?? $0.defaultPaths },
                detectDataSlot: {
                    DataSlotDetection(slot: detected, source: "ui-test", detail: "slot-\(detected.rawValue)")
                },
                deviceDescription: "UI-Test",
                dataServiceIdentifier: { nil },
                captureAccessSnapshot: { _ in testSnapshot },
                setTransferFolder: { _ in false },
                resetAccessCache: { .success(()) }
            )
            return CarrierSwitchModel(
                engine: engine,
                defaults: nil,
                initialBackupRecords: records,
                environment: env
            )
        }
    }
#endif
