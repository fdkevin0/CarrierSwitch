import Foundation
import WQAccess

extension CarrierSlot {
    public var title: String {
        String(localized: .commonSimSlot(rawValue))
    }
}

extension CarrierTarget {
    public var title: String {
        switch self {
        case .cmcc:
            return String(localized: .carrierCmccName)
        case .cmhk:
            return "CMHK"
        case .ctm:
            return "CTM"
        case .nonPublic:
            return "NonPublic"
        }
    }

    public var fullName: String {
        switch self {
        case .cmcc:
            return String(localized: .carrierCmccName)
        case .cmhk:
            return "CMHK"
        case .ctm:
            return "CTM"
        case .nonPublic:
            return "NonPublicNetwork"
        }
    }

    public var code: String {
        switch self {
        case .cmcc:
            return "46000"
        case .cmhk:
            return "45412"
        case .ctm:
            return "45501"
        case .nonPublic:
            return String(localized: .carrierNonPublicCode)
        }
    }

    public var subtitle: String {
        switch self {
        case .cmcc:
            return String(localized: .carrierCmccSubtitle)
        case .cmhk:
            return String(localized: .carrierCmhkSubtitle)
        case .ctm:
            return String(localized: .carrierCtmSubtitle)
        case .nonPublic:
            return String(localized: .carrierNonPublicSubtitle)
        }
    }
}

extension CarrierDescriptor {
    public var title: String {
        switch self {
        case .known(let target):
            return target.title
        case .custom(let name):
            return name
        case .unknown:
            return String(localized: .commonUnknown)
        }
    }

    public var shortName: String {
        switch self {
        case .known(let target):
            return target.shortName
        case .custom(let name):
            return name
        case .unknown:
            return String(localized: .commonUnknown)
        }
    }

    public var fullName: String {
        switch self {
        case .known(let target):
            return target.fullName
        case .custom(let name):
            return name
        case .unknown:
            return String(localized: .commonUnknown)
        }
    }

    public var code: String {
        switch self {
        case .known(let target):
            return target.code
        case .custom:
            return String(localized: .commonCustomPath)
        case .unknown:
            return String(localized: .commonNotDetected)
        }
    }

    public var summary: String {
        switch self {
        case .known, .custom:
            return "\(fullName) (\(code))"
        case .unknown:
            return fullName
        }
    }
}

extension OperationSummary {
    public var title: String {
        isRestore ? String(localized: .summaryRestoredTitle) : String(localized: .summarySwitchedTitle)
    }

    public var message: String {
        let name = CarrierDescriptor.describe(resultingTarget).fullName
        return isRestore
            ? String(localized: .summaryRestoredMessage(slot.title, name))
            : String(localized: .summarySwitchedMessage(slot.title, name))
    }
}

extension LinkState {
    public var localizedTitle: String {
        switch self {
        case .missing:
            return String(localized: .linkKindMissing)
        case .symbolicLink:
            return String(localized: .linkKindSymbolicLink)
        case .directory:
            return String(localized: .linkKindDirectory)
        case .regularFile:
            return String(localized: .linkKindRegularFile)
        case .other:
            return String(localized: .linkKindOther)
        }
    }
}

extension BackupItem.Kind {
    public var localizedTitle: String {
        switch self {
        case .automatic:
            return String(localized: .backupKindAutomatic)
        case .manual:
            return String(localized: .backupKindManual)
        }
    }
}

extension DirectoryDiagnostics {
    public var formattedLines: [String] {
        var lines: [String] = []
        if let owner = directoryOwnerUID, let flags = directoryFlags {
            lines.append("directoryOwner: uid=\(owner), appUid=\(appUID)")
            lines.append("directoryFlags: \(flags)")
        } else {
            lines.append("directoryOwner: unreadable, appUid=\(appUID)")
        }

        if let linkOwner = linkOwnerUID, let linkFlags {
            lines.append("linkOwner: uid=\(linkOwner), flags=\(linkFlags)")
        }
        return lines
    }
}

extension BackupDeleteFailure {
    public var localizedMessage: String {
        let detail: String
        switch reason {
        case .posix(let err):
            detail = CarrierEngine.posixErrorDescription(err)
        case .notSymlink:
            detail = String(localized: .errorBackupDeleteNotSymlink)
        }
        return String(localized: .errorBackupDeleteItem(name, detail))
    }
}

extension EngineError {
    public var localizedMessage: String {
        switch self {
        case .invalidBackupName(let name):
            return Self.withOptionalDetail(String(localized: .errorInvalidBackupName), name)
        case .directoryMissing:
            return String(localized: .errorDirectoryMissing)
        case .directoryNotADirectory:
            return String(localized: .errorDirectoryNotADirectory)
        case .permissionDenied(let err):
            return Self.withErrno(String(localized: .errorPermissionDenied), err)
        case .linkMissing(let slot):
            return String(localized: .errorLinkMissing(slot.linkName))
        case .linkNotSymlink(let slot):
            return String(localized: .errorLinkNotSymlink(slot.linkName))
        case .backupExists(let name):
            return Self.withOptionalDetail(String(localized: .errorBackupExists), name)
        case .backupNotFound:
            return String(localized: .errorBackupNotFound)
        case .targetMissing(let candidates):
            let list = candidates.map(\.rawValue).joined(separator: "\n")
            return Self.withOptionalDetail(String(localized: .errorTargetMissing), list)
        case .unlockFailed(let err):
            return Self.withErrno(String(localized: .errorUnlockFailed), err)
        case .ioFailed(let failure, let err):
            return Self.withErrno(failure.localizedBase, err)
        case .verificationFailed:
            return String(localized: .errorVerificationFailed)
        case .partialDelete(let deleted, let failures):
            let header = String(localized: .errorPartialDelete(deleted, failures.count))
            guard !failures.isEmpty else {
                return header
            }
            let details = failures.map(\.localizedMessage).joined(separator: "\n")
            return "\(header)\n\n\(details)"
        }
    }

    private static func withOptionalDetail(_ base: String, _ detail: String) -> String {
        detail.isEmpty ? base : String(localized: .errorWithDetail(base, detail))
    }

    private static func withErrno(_ base: String, _ err: Int32) -> String {
        String(localized: .errorWithDetail(base, CarrierEngine.posixErrorDescription(err)))
    }
}

extension EngineError.IOFailure {
    public var localizedBase: String {
        switch self {
        case .updatePermissions:
            return String(localized: .errorIoUpdatePermissions)
        case .createSymlink:
            return String(localized: .errorIoCreateSymlink)
        case .backupLink:
            return String(localized: .errorIoBackupLink)
        case .activateLink:
            return String(localized: .errorIoActivateLink)
        case .restoreBackup:
            return String(localized: .errorIoRestoreBackup)
        }
    }
}

extension EngineWarning {
    public var localizedMessage: String {
        switch self {
        case .unverifiedTarget(let err):
            return String(localized: .warningUnverifiedTarget(CarrierEngine.posixErrorDescription(err)))
        case .lockDirectoryFailed(let err):
            return String(localized: .warningLockDirectoryFailed(CarrierEngine.posixErrorDescription(err)))
        case .restorePermissionsFailed(let err):
            return String(localized: .warningRestorePermissionsFailed(CarrierEngine.posixErrorDescription(err)))
        case .rollbackIncomplete(let backupName):
            return String(localized: .warningRollbackIncomplete(backupName))
        case .rollbackLinkChanged:
            return String(localized: .warningRollbackLinkChanged)
        case .backupConfirmationFailed:
            return String(localized: .warningBackupConfirmationFailed)
        case .oldBackupRemovalFailed(let name, let err):
            return String(localized: .warningOldBackupRemovalFailed(name, CarrierEngine.posixErrorDescription(err)))
        }
    }
}

extension EngineOutcome {
    public var formattedFailure: String {
        var parts = [failure?.error.localizedMessage ?? String(localized: .errorOperationFailed)]
        if let rollback = failure?.rollback {
            switch rollback {
            case .notAttempted:
                break
            case .succeeded:
                parts.append(String(localized: .errorRollbackSucceeded))
            case .failed:
                parts.append(String(localized: .errorRollbackFailed))
            }
        }
        if !warnings.isEmpty {
            parts.append(warnings.map(\.localizedMessage).joined(separator: "\n"))
        }
        if case .unlockFailed = failure?.error {
            parts.append(String(localized: .errorUnlockRecoveryHint(DirectoryMode.writable.octalString)))
        }
        return parts.joined(separator: "\n\n")
    }
}

@MainActor
extension CarrierSwitchModel {
    public var autoDetectionMessage: String {
        guard let detection = slotDetection else {
            return String(localized: .homeDetectingDataSim)
        }
        guard status?.accessReady == true, let slot = detection.slot else {
            return String(localized: .homeDataSimUnknown)
        }
        let carrierTitle = CarrierDescriptor.describe(statusBySlot[slot]?.linkTarget).title
        return String(localized: .homeDataSimActive(slot.title, carrierTitle))
    }

    public var autoDetectionDetail: String {
        guard let detection = slotDetection else {
            return ""
        }
        return detection.detail.isEmpty ? detection.source : "\(detection.source): \(detection.detail)"
    }

    public func switchConfirmationMessage(for target: CarrierTarget) -> String {
        let locked = DirectoryMode.locked.octalString
        var lines = [
            String(
                localized: .confirmSwitchChange(
                    selectedSlot.title,
                    currentDescriptor.summary,
                    CarrierDescriptor.known(target).summary
                )
            ),
            String(localized: .confirmSwitchBackupNote),
        ]
        if isDirectoryLocked {
            lines.append(String(localized: .confirmSwitchRelockNote(locked)))
        } else if lockAfterSwitch {
            lines.append(String(localized: .confirmSwitchLockNote(locked)))
        }
        lines.append(String(localized: .confirmSwitchRestartNote))
        return lines.joined(separator: "\n")
    }

    public func restoreConfirmationMessage(for item: BackupItem) -> String {
        String(
            localized: .confirmRestoreMessage(
                selectedSlot.title,
                CarrierDescriptor.describe(item.target).summary,
                restoreDirectoryMode(for: item).octalString
            )
        )
    }

    public var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            let permissions =
                status.directoryLocked
                ? String(localized: .diagPermissionsLocked(status.directoryModeString))
                : String(localized: .diagPermissionsWritable(status.directoryModeString))
            let readable: String
            if status.linkState.targetExists {
                readable =
                    status.linkState.targetIsDirectory
                    ? String(localized: .diagTargetReadableDirectory)
                    : String(localized: .diagTargetReadableFile)
            } else {
                readable = String(localized: .diagTargetReadableUnverifiable)
            }

            rows += [
                DiagnosticRow(
                    DiagnosticRow.fileAccessTitle,
                    status.accessReady ? String(localized: .commonReady) : String(localized: .commonUnavailable),
                    tone: status.accessReady ? .positive : .warning
                ),
                DiagnosticRow(
                    String(localized: .diagRowSelectedSlot), "\(selectedSlot.title) · \(selectedSlot.linkName)"),
                DiagnosticRow(String(localized: .diagRowDataSim), autoDetectionMessage),
            ]
            if !autoDetectionDetail.isEmpty {
                rows.append(DiagnosticRow(String(localized: .diagRowDetectionSource), autoDetectionDetail, mono: true))
            }
            rows += [
                DiagnosticRow(
                    String(localized: .diagRowPermissions),
                    permissions,
                    tone: status.directoryLocked ? .warning : .neutral
                ),
                DiagnosticRow(String(localized: .diagRowLinkKind), status.linkState.localizedTitle),
                DiagnosticRow(String(localized: .diagRowTarget), currentDescriptor.summary),
                DiagnosticRow(String(localized: .diagRowTargetReadable), readable),
                DiagnosticRow(String(localized: .diagRowBackups), "\(status.backups.count)"),
            ]

            if let snapshot = accessSnapshot {
                let carrierText: String =
                    switch snapshot.hotdogCarrierState {
                    case .missing:
                        String(localized: .commonNotConfigured)
                    case .unchecked:
                        String(localized: .commonUnverified)
                    case .ready:
                        String(localized: .commonReady)
                    @unknown default:
                        String(localized: .commonUnknown)
                    }
                let carrierTone = Self.markerTone(for: snapshot.hotdogCarrierState, accessReady: status.accessReady)
                rows += [
                    DiagnosticRow(
                        "worse_query",
                        snapshot.worseQueryAvailable
                            ? String(localized: .commonAvailable)
                            : String(localized: .commonUnavailable),
                        tone: snapshot.worseQueryAvailable ? .positive : .muted
                    ),
                    DiagnosticRow("App Group", snapshot.appGroup ?? String(localized: .commonNone), mono: true),
                    DiagnosticRow("hotd0g", snapshot.hotdogStatus, mono: true),
                    DiagnosticRow(String(localized: .diagRowHotdogMarker), carrierText, tone: carrierTone),
                ]
            }
        }
        return rows + [
            DiagnosticRow("BundleLinks", (status?.directory ?? directory).rawValue, mono: true),
            DiagnosticRow(String(localized: .diagRowSystem), deviceDescription),
        ]
    }
}
