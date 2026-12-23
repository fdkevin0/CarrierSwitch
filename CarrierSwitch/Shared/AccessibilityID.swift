import Foundation

enum AccessibilityID {
    static let slotPicker = "slot-picker"
    static let autoDetectionMessage = "auto-detection-message"
    static let useDataSlotButton = "use-data-slot-button"
    static let diagnosticsButton = "diagnostics-button"
    static let lockDirectoryToggle = "lock-directory-toggle"
    static let directoryModeLabel = "directory-mode-label"
    static let lockAfterSwitchToggle = "lock-after-switch-toggle"
    static let allBackupsLink = "all-backups-link"
    static let chooseFolderButton = "choose-folder-button"
    static let retryAccessButton = "retry-access-button"
    static let deleteOldBackupsButton = "delete-old-backups-button"
    static let shareDiagnosticsButton = "share-diagnostics-button"
    static let resetAccessCacheButton = "reset-access-cache-button"
    static let summaryDoneButton = "summary-done-button"
    static let summaryTitle = "summary-title"
    static let swipeDeleteButton = "swipe-delete-button"
    static let swipeRestoreButton = "swipe-restore-button"

    static func targetRow(_ rawTarget: String) -> String {
        "target-row-\(rawTarget)"
    }

    static func backupRow(_ name: String) -> String {
        "backup-row-\(name)"
    }
}

enum UITestLaunch {
    static let scenarioKey = "CARRIERSWITCH_TEST_SCENARIO"
    static let rootPathKey = "CARRIERSWITCH_TEST_ROOT"
    static let dataSlotKey = "CARRIERSWITCH_TEST_DATA_SLOT"
    static let lockedKey = "CARRIERSWITCH_TEST_LOCKED"
    static let backupsKey = "CARRIERSWITCH_TEST_BACKUPS"

    enum Scenario: String {
        case ready
        case needsAccess = "needs-access"
    }

    enum BackupsPreset: String {
        case none
        case single
        case withOldAndManual = "with-old-and-manual"
    }
}
