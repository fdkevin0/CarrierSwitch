import Foundation
import WQAccess

extension CarrierSlot {
    var title: String {
        String(localized: .sim(rawValue))
    }
}

extension LinkState {
    var localizedTitle: String {
        switch self {
        case .missing:
            return String(localized: .missing)
        case .symbolicLink:
            return String(localized: .symbolicLink)
        case .directory:
            return String(localized: .directory)
        case .regularFile:
            return String(localized: .regularFile)
        case .other:
            return String(localized: .other)
        }
    }
}

extension BackupItem.Kind {
    var localizedTitle: String {
        switch self {
        case .automatic:
            return String(localized: .automatic)
        case .manual:
            return String(localized: .manual)
        }
    }
}

extension EngineError {
    var localizedMessage: String {
        switch self {
        case .invalidBackupName(let name):
            return String(localized: .invalidBackupFilename) + detailSuffix(name)
        case .directoryMissing:
            return String(localized: .bundleLinksDirectoryNotFound)
        case .directoryNotADirectory:
            return String(localized: .bundleLinksPathIsNotADirectory)
        case .permissionDenied(let err):
            return String(localized: .permissionDeniedForBundleLinks) + errnoSuffix(err)
        case .linkMissing(let slot):
            return String(localized: .notFoundNoChangesWereMade(slot.linkName))
        case .linkNotSymlink(let slot):
            return String(localized: .isNotASymbolicLinkNoChangesWereMade(slot.linkName))
        case .backupExists(let name):
            return String(localized: .backupFileAlreadyExists) + detailSuffix(name)
        case .backupNotFound:
            return String(localized: .backupNotFoundOrIsNoLongerAValidSymbolicLink)
        case .targetMissing(let candidates):
            return String(localized: .targetCarrierBundleNotFound)
                + detailSuffix(candidates.map(\.rawValue).joined(separator: "\n"))
        case .unlockFailed(let err):
            return String(localized: .couldNotTemporarilyUnlockBundleLinks) + errnoSuffix(err)
        case .ioFailed(let failure, let err):
            return failure.localizedBase + errnoSuffix(err)
        case .verificationFailed:
            return String(localized: .verificationFailedAfterWritingRollbackWasAttempted)
        case .partialDelete(let deleted, let failed):
            return String(localized: .deletedBackupSFailed(deleted, failed))
        }
    }

    private func detailSuffix(_ detail: String) -> String {
        detail.isEmpty ? "" : " (\(detail))"
    }

    private func errnoSuffix(_ err: Int32) -> String {
        " (\(CarrierEngine.posixErrorDescription(err)))"
    }
}

extension EngineError.IOFailure {
    var localizedBase: String {
        switch self {
        case .updatePermissions:
            return String(localized: .couldNotUpdateBundleLinksPermissions)
        case .createSymlink:
            return String(localized: .couldNotCreateTheNewSymbolicLink)
        case .backupLink:
            return String(localized: .couldNotBackUpTheCurrentSymbolicLink)
        case .activateLink:
            return String(localized: .couldNotActivateTheNewSymbolicLink)
        case .restoreBackup:
            return String(localized: .couldNotRestoreTheSelectedBackup)
        }
    }
}

extension EngineWarning {
    var localizedMessage: String {
        switch self {
        case .unverifiedTarget(let reason):
            return String(localized: .targetCouldNotBePreVerifiedSymlinkWasWrittenInOrder(reason))
        case .lockDirectoryFailed(let err):
            return String(
                localized: .operationSucceededButLockingBundleLinksFailed(CarrierEngine.posixErrorDescription(err))
            )
        case .restorePermissionsFailed(let err):
            return String(localized: .couldNotRestoreDirectoryPermissions(CarrierEngine.posixErrorDescription(err)))
        case .rollbackIncomplete(let backupName):
            return String(localized: .rollbackDidNotComplete(backupName))
        case .rollbackLinkChanged:
            return String(localized: .theSymlinkChangedDuringRollbackAndWasLeftUntouchedCheckBackups)
        case .backupConfirmationFailed:
            return String(localized: .couldNotConfirmTheNewestBackupOlderAutomaticBackupsWereKept)
        case .oldBackupRemovalFailed(let name, let err):
            return String(localized: .couldNotRemoveOldBackup(name, CarrierEngine.posixErrorDescription(err)))
        case .backupDeleteFailed(let name, let reason):
            return String(localized: .couldNotDeleteBackup(name, reason))
        }
    }
}

extension OperationResult {
    var formattedFailure: String {
        var parts = [error?.localizedMessage ?? String(localized: .operationFailed)]
        if let rollback = swap?.rollback {
            switch rollback {
            case .notAttempted:
                break
            case .succeeded:
                parts.append(String(localized: .changesWereRolledBackAutomatically))
            case .failed:
                parts.append(String(localized: .automaticRollbackDidNotCompleteVerifyTheCurrentSymlink))
            }
        }
        if !warnings.isEmpty {
            parts.append(warnings.map(\.localizedMessage).joined(separator: "\n"))
        }
        if case .unlockFailed = error {
            parts.append(
                String(
                    localized:
                        .bundleLinksIsCurrentlyReadOnlyRestorePermissionsToInAFileManagerAndDisableLockAfterSwitchBeforeRetrying(
                            DirectoryMode.writable.octalString
                        )
                )
            )
        }
        return parts.joined(separator: "\n\n")
    }
}

@MainActor
extension CarrierSwitchModel {
    var autoDetectionMessage: String {
        guard let detection = slotDetection else {
            return String(localized: .detectingActiveDataSim)
        }
        guard status?.accessReady == true, let slot = detection.slot else {
            return String(localized: .couldNotDetectActiveDataSimSelectASlotManually)
        }
        let shortName = CarrierDescriptor.describe(statusBySlot[slot]?.linkTarget).shortName
        return String(localized: .activeDataSim(slot.title, shortName))
    }

    var autoDetectionDetail: String {
        guard let detection = slotDetection else {
            return ""
        }
        return detection.detail.isEmpty ? detection.source : "\(detection.source): \(detection.detail)"
    }

    func switchConfirmationMessage(for target: CarrierTarget) -> String {
        let locked = DirectoryMode.locked.octalString
        var lines = [
            String(
                localized: .changeFromTo(
                    selectedSlot.title,
                    currentDescriptor.summary,
                    CarrierDescriptor.from(target: target).summary
                )
            ),
            String(localized: .theCurrentSymlinkWillBeSavedAsABackup),
        ]
        if isDirectoryLocked {
            lines.append(String(localized: .bundleLinksWillBeUnlockedTemporarilyAndLockedAgainAfterSwitching(locked)))
        } else if lockAfterSwitch {
            lines.append(String(localized: .bundleLinksWillBeLockedAfterSwitching(locked)))
        }
        lines.append(String(localized: .restartIPhoneForChangesToTakeEffect))
        return lines.joined(separator: "\n\n")
    }

    func restoreConfirmationMessage(for item: BackupItem) -> String {
        String(
            localized: .restoreToAndSetDirectoryPermissionsToTheCurrentLinkWillBeSavedAsABackupRestartIPhoneToApply(
                selectedSlot.title,
                CarrierDescriptor.describe(item.target).summary,
                restoreDirectoryMode(for: item).octalString
            )
        )
    }

    var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            let permissions =
                status.directoryLocked
                ? String(localized: .locked(status.directoryModeString))
                : String(localized: .writable(status.directoryModeString))
            let readable: String
            if status.linkState.targetExists {
                readable =
                    status.linkState.targetIsDirectory
                    ? String(localized: .readableDirectory)
                    : String(localized: .readable)
            } else {
                readable = String(localized: .unverifiableInSandbox)
            }

            rows += [
                DiagnosticRow(
                    String(localized: .fileAccess),
                    status.accessReady ? String(localized: .ready) : String(localized: .unavailable),
                    tone: status.accessReady ? .positive : .warning
                ),
                DiagnosticRow(String(localized: .selectedSlot), "\(selectedSlot.title) · \(selectedSlot.linkName)"),
                DiagnosticRow(String(localized: .dataSim), autoDetectionMessage),
            ]
            if !autoDetectionDetail.isEmpty {
                rows.append(DiagnosticRow(String(localized: .detectionSource), autoDetectionDetail, mono: true))
            }
            rows += [
                DiagnosticRow(
                    String(localized: .permissions),
                    permissions,
                    tone: status.directoryLocked ? .warning : .neutral
                ),
                DiagnosticRow(String(localized: .linkKind), status.linkState.localizedTitle),
                DiagnosticRow(String(localized: .target), currentDescriptor.summary),
                DiagnosticRow(String(localized: .targetReadable), readable),
                DiagnosticRow(String(localized: .backups), "\(status.backups.count)"),
            ]

            if let snapshot = accessSnapshot {
                let carrierText: String =
                    switch snapshot.hotdogCarrierState {
                    case .missing:
                        String(localized: .notConfigured)
                    case .unchecked:
                        String(localized: .unverified)
                    case .ready:
                        String(localized: .ready)
                    @unknown default:
                        String(localized: .unknown)
                    }
                let carrierTone = Self.markerTone(for: snapshot.hotdogCarrierState, accessReady: status.accessReady)
                rows += [
                    DiagnosticRow(
                        "worse_query",
                        snapshot.worseQueryAvailable ? String(localized: .available) : String(localized: .unavailable),
                        tone: snapshot.worseQueryAvailable ? .positive : .muted
                    ),
                    DiagnosticRow("App Group", snapshot.appGroup ?? String(localized: .none), mono: true),
                    DiagnosticRow("hotd0g", snapshot.hotdogStatus, mono: true),
                    DiagnosticRow(String(localized: .hotd0GMarker), carrierText, tone: carrierTone),
                ]
            }
        }
        return rows + [
            DiagnosticRow("BundleLinks", (status?.directory ?? directory).rawValue, mono: true),
            DiagnosticRow(String(localized: .system), deviceDescription),
        ]
    }
}
