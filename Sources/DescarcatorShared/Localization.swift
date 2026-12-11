// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Arayüz dilleri. `system`, macOS'un tercih ettiği dili izler.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case tr
    case ro

    public static let supportedCodes = ["en", "tr", "ro"]

    public var id: String { rawValue }

    public var nativeName: String? {
        switch self {
        case .system: nil
        case .en: "English"
        case .tr: "Türkçe"
        case .ro: "Română"
        }
    }

    public var flag: String {
        switch self {
        case .system: "🌐"
        case .en: "🇬🇧"
        case .tr: "🇹🇷"
        case .ro: "🇷🇴"
        }
    }

    public func resolvedCode(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if self != .system { return rawValue }
        for identifier in preferredLanguages {
            let code = Locale(identifier: identifier).language.languageCode?.identifier ?? String(identifier.prefix(2))
            if Self.supportedCodes.contains(code) { return code }
        }
        return "en"
    }
}

/// Her dil için Localizable.strings tablolarını tutar; uygulama içinde anında dil değişimine izin verir.
public struct StringTable: Sendable {
    public let tables: [String: [String: String]]

    public init(tables: [String: [String: String]]) {
        self.tables = tables
    }

    public init(bundle: Bundle) {
        var loaded: [String: [String: String]] = [:]
        for code in AppLanguage.supportedCodes {
            if let url = bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: code),
               let table = Self.load(contentsOf: url) {
                loaded[code] = table
            }
        }
        self.init(tables: loaded)
    }

    public static func load(contentsOf url: URL) -> [String: String]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String]
    }

    /// Eksik çeviride İngilizceye, o da yoksa anahtarın kendisine düşer.
    public func string(_ key: LKey, language code: String) -> String {
        tables[code]?[key.rawValue] ?? tables["en"]?[key.rawValue] ?? key.rawValue
    }
}

/// Tüm arayüz metinlerinin anahtarları. Her anahtar tr/en/ro tablolarında birebir bulunmalıdır (testlerle denetlenir).
/// Scripts/dev/generate_strings.py ile strings_source.py'den üretilir; elle değiştirmeyin.
public enum LKey: String, CaseIterable, Sendable {
    // Genel
    case appName, appTagline, unknown, buttonCancel, buttonOK, buttonChoose, buttonClose, buttonShowInFinder
    case speedFormat, unitKBps, searchPrompt, subtitleActive
    // Menüler
    case menuAbout, menuCheckEngineUpdates, menuCheckAppUpdates, menuAddLinks, menuOpenTorrent, menuNewConnection
    case menuNewBrowserWindow, menuEditConnection, menuDuplicateConnection, menuTransfer, menuResume, menuPause
    case menuResumeAll, menuPauseAll, menuRetry, menuResumeNow, menuQueue, menuMoveTop, menuMoveUp, menuMoveDown
    case menuMoveBottom, menuReveal, menuCopySource, menuRemove, menuShowInTrash, menuRemoveAndTrash
    case menuRemoveCompleted, menuClearAll, menuClearFilter, menuClearHelp, menuClearFilterHelp, menuInspector
    case menuWebsite, menuEngineWebsite, menuVerify, menuReannounce, menuMoveData, menuDownloadElsewhere
    case menuDuplicateTransfer, downloadElsewhereConflictTitle, downloadElsewhereConflictMessage
    case downloadElsewhereMissingMessage, toastDownloadElsewhere, panelOpenTorrent
    // Araç çubuğu
    case toolbarAddLinks, toolbarOpenTorrent, toolbarNewConnection, toolbarResume, toolbarPause, toolbarRemove
    case toolbarInspector, statusBarDownload, statusBarUpload
    // Kenar çubuğu
    case sidebarHome, sidebarTransfers, sidebarConnections, filterAll, filterDownloading, filterSeeding, filterPaused
    case filterCompleted, filterFailed, filterWaitingForDisk, sidebarNearby, nearbyFind, nearbySearching
    case nearbyNoneFound, nearbyListeningHelp, nearbyStop, nearbyHelp, nearbyResolveFailed
    // Karşılama
    case welcomeTitle, welcomeSubtitle, welcomeDropHint
    // Motorlar
    case engineRoleAria2, engineRoleTransmission, engineRoleRclone, engineRunning, engineStarting, enginesStarting
    case engineStopped, engineFailed, engineRestart, engineStoppedUnexpectedly
    // Aktarım durumu
    case statusQueued, statusFetchingMetadata, statusChecking, statusDownloading, statusUploading, statusSeeding
    case statusPaused, statusCompleted, statusFailed, statusStopped, statusWaitingForDisk, diskWaitMissing
    case diskWaitSpace, diskWaitSpaceUnknown, diskWaitHelp, diskWaitSpaceGrowth, diskWaitSpaceRefusedHelp, progressOf
    case progressRemaining, progressPeers, progressRatio, noteInterrupted, noteEngineNotRunning, noteMissingInEngine
    case noteRestartsCurrentFile, noteWaitingForFolderAccess, noteFolderInAppData, noteWaitingForFileAccess
    case noteQueuedToSeed, noteStalled, notePausedWhileWaitingForDisk, noteNoSpaceDespiteFreeSpace, noteBlockedByMacOS
    case blockedByMacOSHelp, noteFolderNotCreated, noteFolderNotWritable, noteFileNameTooLong
    case chosenFolderNotWritableTitle, chosenFolderReadOnlyVolume, chosenFolderLocked, chosenFolderNoPermission
    case chosenFolderChooseAnother, chosenFolderUseAnyway, openPrivacySettings, noteChecksumMismatch
    case noteTooLargeForFat, noteDataInTrash, noteDataPartlyInTrash, noteUploadSourceChanged
    // Ayrıntılar
    case detailNoSelection, detailEngine, detailDirection, directionDownload, directionUpload, detailSize, detailDone
    case detailUploaded, detailRatio, detailSpeed, detailRemaining, detailPeers, detailConnections, detailSeeders
    case detailPeerCounts, detailLocation, detailFinalLocation, detailSource, detailAdded, detailFinished, detailError
    case detailExpectedChecksum, detailNote, detailLeftOut, detailFiles, detailMoreFiles, detailAutoRenamed
    case identicalCopyTitle, identicalCopyMessage, identicalCopyChanged, detailRiskyFile, detailDeceptiveName
    // Torrent ayrıntıları
    case inspectorTabs, inspectorTabInfo, inspectorTabFiles, inspectorTabPeers, inspectorTabTrackers, filesSelectAll
    case filesSelectedSummary, filesWaitingForMetadata, filesNone, fileDownloadToggle, fileLastWanted, filePriority
    case filePriorityHelp, priorityHigh, priorityNormal, priorityLow, peersNone, peersSummary, peerHas, peerEncrypted
    case peerIncoming, peerUTP, peerFlags, trackersNone, trackerTier, trackerBackup, trackerAnnouncing
    case trackerNotAnnounced, trackerSucceeded, trackerFailed, trackerLastAnnounce, trackerNextAnnounce
    // Torrent ayarları
    case inspectorTabOptions, torrentOptionsSpeed, torrentLimitDownload, torrentLimitUpload, torrentHonorsGlobal
    case torrentBandwidthPriority, torrentOptionsSeeding, torrentSeedRatio, torrentSeedIdle, seedLimitGlobal
    case seedLimitCustom, seedLimitUnlimited, torrentIdleMinutes, torrentOptionsNote, torrentOptionsPeers
    case torrentPeerLimit, torrentOptionsUnavailable
    // Torrent ekleme penceresi
    case addTorrentTitle, addTorrentQueue, addTorrentFilesSummary, addTorrentSelected, addTorrentDeselectAll
    case addTorrentNoFiles, addTorrentMagnetNote, addTorrentPrivate, addTorrentStartNow, addTorrentAdd, addTorrentSkip
    case addTorrentNameInUse, addTorrentNameInUseFiles, addTorrentKeepBoth, addTorrentNameSkip, addTorrentUseExisting
    case addTorrentMagnetNameLabel, torrentNameKeepBothShort, torrentNameSkipShort, torrentNameUseExistingShort
    case toastTorrentKeptBoth, toastTorrentKeptBothMany, toastMetalinkKeptBoth, toastServerPartialsExcluded
    case toastServerPartialsLeft, toastServerPartialsLeftInFolder, noteServerPartialsLeft, toastMetalinkKeptBothMany
    case errorMetalinkRefused, errorMetalinkDownload, errorMetalinkTooLarge, errorMetalinkRetry
    case toastTorrentNameSkipped, torrentReplaceTrashFailed, moveDataTitle, moveDataConflictTitle
    case moveDataConflictMessage, moveDataReplaceTitle, moveDataReplaceMessage, moveDataTrashFailed
    case moveDataWaitingForAccess, moveDataNotOwned, moveDataTimedOut, moveDataIncompleteFailed, moveDataNoSpace
    case moveDataPartial, moveDataPartialForeign, moveDataOtherDisk, moveLinkDataFailed, moveLinkDataConflictMessage
    case moveLinkDataWaitingForAccess, settingsAddingTorrents, settingsStartAdded, settingsShowAddWindow
    case settingsShowAddWindowNote, settingsIncompleteFolder, settingsIncompleteFolderNote
    case settingsIncompleteFolderPath
    // Torrent oluşturma
    case menuCreateTorrent, createTorrentTitle, createTorrentSubtitle, createTorrentSource, createTorrentNoSource
    case createTorrentTrackers, createTorrentTrackersNote, createTorrentComment, createTorrentPrivate
    case createTorrentPrivateNeedsTracker, createTorrentPieceSize, createTorrentPieceAuto, createTorrentSeed
    case createTorrentCreate, createTorrentHashing, createTorrentProgress, createTorrentDone, createTorrentDoneSkipped
    case createTorrentDoneLeftOut, createTorrentOnlyProtected, createTorrentSpecialSource, createTorrentProtectedItem
    case createTorrentFailedTitle, createTorrentToolMissing, panelSaveTorrent, createTorrentSeedNote
    case createTorrentSeedIncompleteTitle, createTorrentSeedIncomplete, createTorrentSeedChanged
    case createTorrentSeedBusy, createTorrentSeedNoParent
    // Bağlantı ekleme
    case addLinksTitle, addLinksSubtitle, addLinksDestination, addLinksAdd, addLinksUnsupported, addLinksDuplicates
    case addLinksReferer, addLinksRefererPrompt, addLinksRefererHint, addLinksRefererInvalid, recentFoldersTitle
    case recentFoldersClear, addLinksPattern, addLinksPatternTooMany, addLinksPatternExpand, addLinksPatternHelp
    case addLinksSkipDuplicates, addLinksMarkInList, addLinksMarkInListHelp, addLinksMarkDownloaded
    case addLinksMarkDownloadedHelp, addLinksChecksum, addLinksChecksumPrompt, addLinksChecksumHint
    case addLinksChecksumValid, addLinksChecksumInvalid, addLinksChecksumWeak, addLinksChecksumAmbiguous
    case addLinksChecksumNeedsOneLink, linkMagnet, linkTorrentURL, linkTorrentFile, linkMetalink, linkWeb
    case linkUnsupported
    // Kaldırma
    case removeTrashTitle, removeTrashMessage, removeTrashButton, toastTrashFailed, toastMovedToTrashOne
    case toastMovedToTrashMany, toastUndo, toastPutBackOne, toastPutBackMany, toastPutBackRenamed, toastPutBackFailed
    case toastPutBackMissing, toastPutBackReaddedOne, toastPutBackReaddedMany, removeTrashSize
    // Uzak dosyalar
    case browserName, browserSize, browserModified, browserDownload, browserUpload, browserUploadHelp
    case browserNewFolder, browserNewFolderTitle, browserNewFolderPlaceholder, browserNewFolderCreate, browserNewFile
    case browserNewFileTitle, browserNewFilePlaceholder, browserCopyAddress, browserCopyRclonePath, toastAddressCopied
    case errorNoAddress, browserQuickLook, browserDelete, browserOpen, browserUp, browserReload, browserEmpty
    case browserErrorTitle, browserNoConnection, browserNoConnectionHint, browserSharedGoogleClient, browserDisconnect
    case browserDisconnectedTitle, browserDisconnectedMessage, browserConnect, browserOpenInNewWindow
    case browserWindowTitle, browserWindowConnection, browserWindowNoConnectionHint, sessionOpen
    case disconnectConfirmTitle, disconnectConfirmMessage, disconnectTransfersTitle, disconnectTransfersMessage
    case disconnectKeepTransfers, disconnectStopTransfers, browserSharedClientSwitch, browserShareLink, shareLinkTitle
    case shareLinkSignedNote, shareLinkPublicNote, shareLinkExpiry, shareLinkHour, shareLinkDay, shareLinkWeek
    case shareLinkCreate, shareLinkCopy, shareLinkCopied, shareLinkExpires, shareLinkNoExpiry, deleteRemoteTitle
    case deleteRemoteMessage, deleteRemoteButton, uploadReplaceButton, toastUploadAdded, toastUploadRenamed
    case toastTargetTakenRenamed, errorTargetTaken, toastUploadTrashed, toastUploadKept, toastUploadKeptChanged
    case toastUploadKeptMissing, toastUploadKeptLink, toastUploadKeptSpecial, toastUploadKeptProtected
    case toastUploadKeptICloud, toastUploadKeptLocation, toastUploadKeptUnrecorded, toastUploadRenamedMany
    case toastDiskRenamed, toastDiskRenamedMany, toastTooLargeForFat, toastTooLargeForFatMany, addLinksFatNote
    case diskUnencryptedNote, diskUnencryptedNoteNotMac, addTorrentTooLargeOne, addTorrentTooLargeSome
    case toastTooLargeDeselected, toastTooLargeStopped
    // Bağlantılar
    case connectionTitle, connectionSubtitle, connectionKind, connectionName, connectionNamePrompt
    case connectionStorageNote, connectionOAuthNote, connectionHelp, connectionSave, connectionEditTitle
    case connectionDuplicateTitle, connectionEditSubtitle, connectionSaveChanges, connectionAnonymous
    case connectionEditLimited, connectionEditSignInNote, connectionRenameBusy, connectionRemove
    case connectionProblemName, connectionProblemNameInUse, connectionProblemMissing, connectionProblemPort
    case connectionProblemURL, removeConnectionTitle, removeConnectionMessage, removeConnectionButton
    case connectionStorageEncrypted, connectionSignIn, connectionBrowserNote, connectionGoogleNote
    case connectionMicrosoftNote, connectionEncryptFirst, connectionSignInHelp, connectionOwnClientHelp
    case connectionOwnClientToggle, connectionDescarcatorApp, connectionGoogleDrives, connectionMicrosoftNoteOwnApp
    case connectionReauthorize, connectionS3Providers, connectionS3Other, connectionSuggestions, connectionS3Note
    case connectionDAVNote, fieldHost, fieldPort, fieldUser, fieldPassword, fieldKeyFile, fieldURL, fieldVendor
    case fieldAccessKey, fieldSecretKey, fieldRegion, fieldEndpoint, fieldDomain, fieldOptional, fieldUnchanged
    case fieldStartFolder, fieldStartFolderPrompt, fieldClientID, fieldClientSecret, fieldAccount, fieldKey
    case fieldAzureAccount, fieldAzureKey, fieldB2KeyID, fieldB2Key, fieldSwiftKey, fieldRackspaceKey, fieldSASURL
    case fieldAuthURL, fieldTenant, fieldTenantDomain, fieldUserDomain, fieldSite, fieldAPIKey, fieldAppleID
    case fieldTwoFactor, fieldMailboxPassword, fieldBucketLocation, fieldStorageClass, fieldServerSideEncryption
    case fieldObjectACL, fieldBucketACL, connectionUploadDefaults, connectionUploadDefaultsNote, fieldProjectNumber
    case fieldServiceAccountFile, profileGCSServiceAccount, profileAzureSAS, connectionGCSNote, connectionICloudNote
    case connectionProtonNote
    // Tarayıcıda oturum açma
    case setupBrowserDescarcator, reauthTitle, reauthSubtitle, setupReauthVerifyFailed, toastReauthorized
    case setupWorking, setupBrowser, setupBrowserHint, setupOpenBrowser, setupContinue, setupTryAgain, setupTimedOut
    case setupNoticeTitle, setupVerifying, setupVerifyFailed, setupYes, setupNo, setupOtherValue, setupSharedClientID
    case setupSharedClientIDDetail, googleGuideTitle, googleGuideStepProject, googleGuideStepConsent
    case googleGuideStepClient, googleGuideStepPublish, googleGuideOpenConsole, setupSharedDrive
    case setupChooseSharedDrive, setupOneDriveType, setupTypeOneDrive, setupTypeSharePointRoot, setupTypeSiteURL
    case setupTypeSearch, setupTypeDriveID, setupTypeSiteID, setupTypePath, setupChooseDrive, setupOtherChoice
    case setupOtherDrives, setupOtherDrivesNote, setupUnnamedDrive, setupEnterDriveID, setupDriveOK, setupSiteURL
    case setupSharePointPath, setupSearchTerm, setupChooseSite, setupDriveID, setupSiteID, setupTwoFactorDetail
    case setupReplaceToken
    // Yapılandırma şifrelemesi
    case encryptTitle, encryptMessage, encryptButton, encryptDecline, decryptTitle, decryptMessage, decryptButton
    case encryptedTitle, encryptedMessage
    // Bildirimler
    case notifyFinishedTitle, notifyUploadedTitle, notifyBatchItems, notifyFailedTitle, notifyNoSpaceTitle
    case notifyDiskResumedTitle, notifyDiskTransfers, toastAdded, toastDuplicate, toastCopied, toastDefaultApp
    case quitConfirmTitle, quitConfirmMessage, quitConfirmButton, quitConfirmSuppress
    // Hatalar
    case errorTitle, errorAddTitle, errorEngineNotFound, errorEngineLaunch, errorEngineNotResponding
    case errorEngineMayBeBlocked, errorSandboxUnavailable, errorSandboxFailed, sandboxFailedTitle
    case sandboxFailedMessage, sandboxRunWithout, sandboxProtectedFolderTitle, sandboxProtectedFolderMessage
    case sandboxProtectedFolderAllow, sandboxProtectedFolderDeny, sandboxReportedFolderTitle
    case sandboxReportedFolderMessage, sandboxReadItemTitle, sandboxReadItemMessage, uploadProtectedTitle
    case uploadProtectedMessage, uploadQuoteNameTitle, uploadQuoteNameMessage, leftOutProtected, leftOutProtectedHelp
    case leftOutICloud, leftOutICloudHelp, datalessTitle, datalessMessage, datalessDownloadOnlyMessage
    case datalessNoSpace, datalessDownloadFirst, datalessLeaveOut, datalessRememberedForPair, datalessStillInICloud
    case toastICloudDownloading, errorEngineUnreachable, errorUnauthorized, errorHTTP, errorInvalidResponse
    case errorRclonePasswordMissing, errorKeychain, errorRclonePasswordCharacters, errorRcloneEncryption
    case errorInvalidPath, errorSaveFailed, errorStoreCorrupt, errorReplacedFileSetAside
    // Ayarlar
    case settingsGeneral, settingsTransfers, settingsTorrents, settingsConnections, settingsEngines, settingsLanguage
    case languageSystem, restartWarningTitle, restartMenuBarNotice, settingsAppearance, appearanceSystem
    case appearanceLight, appearanceDark, settingsNotify, settingsSyncReminder, settingsSyncReminderOff
    case settingsSyncReminderDays, settingsSyncReminderNote, settingsMenuBar, settingsDockProgress, settingsDockSpeed
    case settingsMenuBarSpeed, settingsPreventSleep, settingsPreventSleepNote, settingsPowerSection
    case settingsKeepDisplayAwake, settingsKeepDisplayAwakeNote, settingsPauseOnCriticalBattery
    case settingsPauseOnCriticalBatteryNote, settingsConfirmQuit, settingsDefaultApp, settingsDefaultAppButton
    case settingsDefaultAppNote, defaultAppPartlyFailed, settingsReset, settingsResetConfirm, settingsFinderIcons
    case finderIconsRefresh, finderIconsConfirm, finderIconsDone, finderIconsFooter, finderIconsCacheNote
    case settingsDownloadFolder, settingsMaxActive, settingsConnectionsPerServer, settingsConnectionsNote
    case settingsSpeedLimits, settingsDownloadLimit, settingsUploadLimit, settingsUnlimited, settingsSpeedLimitNote
    case settingsSeedRatio, settingsSeedRatioValue, settingsNetwork, settingsPeerPort, settingsPeerPortThisSession
    case settingsRandomPort, settingsRandomPortNote, settingsPortCheck, settingsPortCheckNote, settingsPortCheckButton
    case settingsPortOpen, settingsPortClosed, settingsFirewallBlocksApp, settingsFirewallBlocksAll
    case settingsFirewallUnknown, settingsFirewallCopyCommand, settingsFirewallCopyHelp, toastFirewallCommandCopied
    case settingsPortCheckFailed, settingsPortForwarding, settingsDHT, settingsPEX, settingsLPD, settingsEncryption
    case settingsUTP, settingsUTPNote, settingsPeerLimitGlobal, settingsPeerLimitPerTorrent, settingsBlocklist
    case settingsBlocklistEnabled, settingsBlocklistURL, settingsBlocklistInvalid, settingsBlocklistWeekly
    case settingsBlocklistUpdate, settingsBlocklistRules, settingsBlocklistNever, settingsBlocklistFailed
    case settingsExtraTrackers, settingsExtraTrackersInvalid, settingsExtraTrackersNote, settingsBlocklistNote
    case encryptionAllowed, encryptionPreferred, encryptionRequired, settingsTorrentNote, settingsSeeding
    case settingsIdleSeeding, settingsIdleSeedingMinutes, settingsRemoveFinishedSeeding
    case settingsRemoveFinishedSeedingNote, settingsQueue, settingsSeedQueue, settingsSeedQueueSize
    case settingsStalledQueue, settingsStalledMinutes, settingsQueueNote, settingsRcloneConfig
    case settingsRcloneConfigDefault, settingsRcloneConfigNote, settingsConnectionList, settingsNoConnections
    case settingsRcloneSecurity, settingsRcloneEncrypt, settingsRcloneEncrypted, settingsRcloneNotEncrypted
    case settingsRcloneEnterPassword, settingsRclonePasswordTitle, settingsRclonePasswordMessage
    case settingsRclonePasswordSave, settingsRcloneBackup, settingsConfirmDisconnect, settingsDiscoverNearby
    case settingsDiscoverNearbyNote, settingsRcloneEncryptNote, settingsRcloneTerminal, settingsRcloneTerminalNote
    case settingsRcloneCopy, settingsEngineStatus, settingsEnginePath, settingsEngineSource, settingsEngineBundled
    case settingsEngineCustom, settingsEngineChoose, settingsEngineChooseMessage, settingsEngineUseBundled
    case settingsEngineSandbox, settingsEngineSandboxOff, settingsEngineSandboxNote, settingsEngineBackgroundPriority
    case settingsEngineBackgroundPriorityNote, settingsEnginesNote
    // Hakkında ve lisanslar
    case aboutVersion, aboutPoweredBy, aboutEngineCredit, aboutRepository, aboutCopyright, aboutAppLicense
    case aboutAria2License, aboutTransmissionLicense, aboutRcloneLicense, aboutNotices, licensePublisher, licenseLabel
    case licenseReadOnly, licenseCopyText, licenseCopied, licenseAppSubtitle, licenseEngineSubtitle
    case licenseNoticesSubtitle
    // Önceki sürümler
    case settingsKeepVersions, settingsKeepVersionsNote, settingsRetention, settingsRetentionLast
    case settingsRetentionDaily, settingsRetentionWeekly, settingsRetentionMonthly, settingsRetentionNote
    case settingsSyncBackupsTimeMachine, settingsSyncBackupsTimeMachineNote, settingsRetentionServers
    case settingsRetentionServersNote, settingsRetentionLocalNote, retentionPreviewCounting, retentionPreviewResult
    case retentionPreviewNote, retentionPreviewApply, settingsRetentionTarget, settingsRetentionTargetAll
    case settingsRetentionPairOwn, settingsRetentionPairNote, retentionConsentTitle, retentionConsentMessage
    case retentionConsentButton, uploadReplaceKeptNote, uploadReplaceLostNote, browserVersions, versionsTitle
    case versionsEmpty, versionsNote, versionsSourceDescarcator, versionsSourceServer, versionsRestore
    case versionsRestoreTitle, versionsRestoreMessage, versionsRestoreMessageUnkept, versionsRestoreButton
    case versionsRestored, errorRemoteExists, errorRemoteTooLarge, errorRemoteInvalidName, errorRemoteNameControl
    case dragOutFailed, dragOutFolderRefused, dragOutTimedOut
    // Sunucuda düzenleme
    case browserEdit, browserEditWith, browserEditWithOther, sidebarEditing, editStateDownloading, editStateEditing
    case editStateModified, editStateUploading, editStateConflict, editStateFailed, editOpenAgain, editUploadNow
    case editShowOnServer, editStop, editUploadTitle, editUploadMessage, editUpload, editNotNow, editUploaded
    case editConflictTitle, editConflictMessage, editConflictReplace, editEndTitle, editEndMessage, editEndUpload
    case editEndDiscard, editRecoveredTitle, editRecoveredMessage
    // Sunucuda taşıma
    case browserRename, browserMoveTo, browserDuplicate, copyWord, renameReplaceTitle, moveTitle, moveItems, moveHere
    case moveNoFolders, toastMoved, toastDuplicated, toastDeletedRemote, activityDeleting, activityMoving
    case activityDuplicating, activityRenaming, activityCreating, activityItems, activityDeletedFiles
    case activityTransfers, notifyRenamedRemote, notifyCreatedRemote, notifyRemoteJobFailed
    // Aynı ad ve indirme yeri
    case browserDownloadTo, browserDownloadAs, openAfterDownload, openAfterRisky, openAfterRiskyGatekeeperOff
    case sameNameTitle, sameNameDownloadSubtitle, sameNameUploadSubtitle, sameNameMore, sameNameOnServer
    case sameNameCaseNote, sameNameKeepBoth, sameNameSkip, sameNameResume, sameNameReplaceLocal, sameNameReplaceRemote
    case sameNameReplaceRemoteUnkept, sameNameContinue, sameNameReplaceButton, sameNameConfirmTitle
    case sameNameShortKeepBoth, sameNameShortSkip, sameNameShortResume, sameNameShortReplace, sameNamePerItem
    case sameNamePerItemNote, toastSkipped
    // Finder birimleri, oturum açınca başlatma ve geçmiş
    case sidebarVolumes, sidebarRecent, volumeMount, volumeMountHelp, volumeUnmount, volumeUnmountHelp
    case volumeMountedHelp, volumeMounting, volumeUnmounting, volumeWaiting, volumePendingHelp, volumeFailingHelp
    case volumeMountAgain, volumeForget, mountFailedTitle, unmountPendingTitle, unmountPendingMessage
    case unmountWaitButton, unmountNowButton, unmountBusyTitle, unmountBusyMessage, unmountForceButton
    case unmountFailedTitle, volumeStoppedTitle, volumeStoppedMessage, volumeStopped, staleRecoveredTitle
    case staleRecoveredMessage, staleFailedMessage, connectionMounted, notifyMountedTitle, notifyUnmountedTitle
    case notifyEjectedPending, notifyUploadFailedTitle, notifyUploadFailedBody, quitUploadsTitle, quitUploadsMessage
    case quitUploadsNote, quitUploadsQuitNow, quitMovesTitle, quitMovesMessage, quitMovesNote, settingsVolumes
    case settingsMountFolder, settingsUseDefault, settingsMountFolderNote, settingsMountReadOnly
    case settingsRemountAtLaunch, settingsNotifyVolumes, settingsMountCache, settingsMountCacheFolder
    case settingsMountCacheAge, settingsMountCacheAgeValue, settingsMountCacheSize, settingsMountCacheSizeValue
    case settingsMountCacheNote, settingsMountSecurityNote, settingsMountSkipDotFiles, settingsMountMetadataNote
    case settingsMountSkipDotFilesNote, settingsStartAtLogin, settingsStartAtLoginNote, loginItemRequiresApproval
    case loginItemOpenSettings, loginItemFailed, loginItemApprovalTitle, settingsReopenLastConnection, historyClear
    case historyRemove
    // Menü çubuğu
    case menuBarIdle, menuBarMore, menuBarSeeding, menuBarOpen, menuBarQuit
    // Aktarım listesi
    case rowStop, rowStopSeeding, rowRemoveAsk, stopTitleOne, stopTitleMany, stopMessage, stopMessageRclone
    case stopButton, stopAndTrashButton, removeAskTitleOne, removeAskTitleMany, removeAskMessage, removeAskButton
    case removeAskTrashButton, toastCleared, toastMovedData, toastSeedingFinishedRemoved
    case toastSeedingFinishedRemovedMany, emptyAllTitle, emptyAllMessage, emptyActiveTitle, emptyActiveMessage
    case emptySeedingTitle, emptySeedingMessage, emptyPausedTitle, emptyPausedMessage, emptyCompletedTitle
    case emptyCompletedMessage, emptyFailedTitle, emptyFailedMessage, emptyWaitingForDiskTitle
    case emptyWaitingForDiskMessage, emptySearchTitle, emptySearchMessage, emptyShowAll, emptyClearSearch
    // Tarayıcı: arama
    case searchPromptBrowser, browserViewOptions, browserShowHidden, browserSearchSubfolders
    case browserSearchSubfoldersHelp, browserSearching, browserSearchTruncated, browserNoMatchesTitle
    case browserNoMatchesMessage, browserNoMatchesSubfoldersMessage, browserOnlyHidden
    // Tarayıcı: bilgi
    case browserGetInfo, infoNoSelection, infoItemsSelected, infoTotalSize, infoKind, infoKindFolder, infoKindFile
    case infoBytes, infoCreated, infoMimeType, infoPath, infoPermissions, infoOwner, infoGroup, infoReadOnlyNote
    case infoChecksums, infoComputeChecksums, infoComputeByDownloading, infoChecksumsSlowNote
    case infoChecksumsDownloadNote, infoComputing, infoNoChecksums, infoItemMissing
    // Aktarım süzgeci
    case settingsSkippedFiles, settingsSkipEnabled, settingsSkipNote, settingsSkipInvalid, settingsSkipReset
    case settingsSkipPresets, settingsSkipPresetAdd, settingsSkipPresetAdded, excludePresetDeveloper
    case excludePresetVersionControl, excludePresetCaches, excludePresetMacOS, settingsUploadSymlinks
    case settingsSymlinksNote, symlinkSkip, symlinkLinks, symlinkFollow, skippedSymlinks, symlinkLoopError
    // Klasör eşitleme
    case sidebarSync, syncNew, syncNow, syncCompare, syncEdit, syncDuplicate, syncShowLocal, syncShowBackups
    case syncTrashBackups, syncUndoLastRun, syncUndoServerRun, syncRemove, syncRunNameUpload, syncRunNameDownload
    case syncRunNameTwoWay, syncStatusNeedsCompare, syncStatusRunning, syncStatusPaused, syncStatusLast
    case syncStatusFailed, syncStatusNever, syncSubtitle, syncLocalFolder, syncNoLocalFolder, syncRemoteFolder
    case syncConnection, syncMode, syncModeUpload, syncModeDownload, syncModeTwoWay, syncModeUploadNote
    case syncModeDownloadNote, syncModeTwoWayNote, syncWebNote, syncInterval, syncIntervalManual, syncIntervalMinutes
    case syncIntervalHours, syncIntervalDay, syncRunOnDiskConnect, syncRunOnDiskConnectHelp, syncICloudLeftOut
    case syncICloudAskAgain, syncMaxDelete, syncCompareHint, syncBaselineNote, syncComparing, syncPlanEmpty
    case syncPlanCopyToRemote, syncPlanCopyToLocal, syncPlanReplaceRemote, syncPlanReplaceLocal, syncPlanRemoveRemote
    case syncPlanRemoveLocal, syncPlanConflict, syncPlanTruncated, syncSave, syncStartBaseline, syncErrorNoLocal
    case syncErrorFolderNotAllowed, syncErrorNoConnection, syncErrorPathTooLong, syncErrorDiskMissing
    case syncErrorEngineBusy, syncErrorTooManyDeletes, syncErrorMarkerMissing, syncErrorNeedsBaseline, syncErrorLocked
    case syncErrorDiskInterrupted, syncErrorRunning, syncErrorPausedRun, syncRemoveTitle, syncRemoveMessage
    case syncRemoveButton, syncTrashTitle, syncTrashMessage, syncTrashButton, syncLeftoversNote, syncQuoteNameNote
    case syncLeftoversTrash, syncLeftoversTrashTitle, syncLeftoversTrashMessage, syncNoBackups, syncUndoTitle
    case syncUndoMessageDownload, syncUndoMessageTwoWay, syncUndoNothing, syncUndoDone, syncUndoPutBackTitle
    case syncUndoPutBackMessage, syncUndoPutBackButton, syncUndoPutBackDone, syncUndoPutBackFailed
    case syncUndoServerTitle, syncUndoServerMessageUpload, syncUndoServerMessageTwoWay
    case syncUndoServerMessageTwoWayUploads, syncUndoServerButton, syncUndoServerNothing, syncUndoServerUnreadable
    case syncUndoServerDone, syncUndoServerDoneFolders, syncUndoServerFailed, syncSummaryFormat
    case syncServerBackupsNotCounted, syncSymlinks, syncMinSize, syncMaxSize, syncSizeNoLimit, syncErrorSizeRange
    case syncIncludeKinds, syncIncludeExtensions, syncIncludeAll, syncIncludeHelp, syncExcludedNote, syncConflicts
    case syncConflictKeepBoth, syncConflictNewer, syncConflictMac, syncConflictServer, notifySyncedTitle
    case notifySyncReminderTitle, notifySyncReminderOne, notifySyncReminderNever, notifySyncReminderMany
    case menuBarSyncOverdueOne, menuBarSyncOverdueMany, toastNoticeSyncPairGone
    // Tarayıcı: geçmiş
    case menuGo, browserBack, browserForward
    // Alternatif hız (madde 14)
    case toolbarAltSpeed, menuAltSpeed, statusAltSpeedOn, settingsAltSpeed, settingsAltSpeedOn, settingsAltSpeedNote
    case settingsAltSchedule, settingsAltScheduleFrom, settingsAltScheduleTo, settingsAltScheduleDays
    case settingsAltScheduleNoDays, settingsAltScheduleNote
    // Ağ: sistem vekil sunucusu (madde 48)
    case settingsProxy, settingsProxyUseSystem, settingsProxyUseSystemNote, settingsProxyHTTP, settingsProxyHTTPS
    case settingsProxyOff, settingsProxyExceptions, settingsProxyNoExceptions, settingsProxyPassword
    case settingsProxyPasswordFound, settingsProxyPasswordMissing, settingsProxyPasswordNote, settingsProxyUnsupported
    case settingsProxySimpleHostnames, settingsProxyScope, settingsTimeoutsLinks, settingsTimeoutsServers
    case settingsConnectTimeout, settingsIdleTimeout, settingsTries, settingsRetryWait, settingsLowLevelRetries
    case settingsRetries, settingsRetrySleep, settingsTimeoutsNote, settingsTimeoutsReset
    case settingsNetworkRestartPending
    // Günlükler ve istatistikler
    case settingsLogs, settingsVerboseLogs, settingsVerboseLogsNote, settingsLogFolder, settingsOpenMessageLog
    case menuStatistics, menuMessageLog, statsThisSession, statsAllTime, statsDownloaded, statsUploaded
    case statsFilesAdded, statsTimeActive, statsSessions, statsReportedBy, statsCountedByApp, statsTorrents
    case statsDownloads, statsSpeeds, statsSinceStart, statsTransferred, statsFilesTransferred, statsChecks
    case statsDeletes, statsErrors, statsElapsed, statsNotRunning, statsNote, logEngineFilter, logAllEngines
    case logSearchPrompt, logCopy, logEmpty, logNoMatches, logShowingNewest, logVerboseOff, logVerboseOn
    // Etiketler ve gruplar (madde 21)
    case sidebarLabels, menuLabels, menuNewLabel, menuRemoveLabels, labelNone, labelPickerTitle, labelFolderHelp
    case labelChooseFolder, labelClearFolder, labelRemoveButton, labelRemoveTitle, labelRemoveMessage
    case labelNamePlaceholder, labelProblemComma, labelProblemTooLong, labelProblemInvalid, labelNewTitle
    case labelNewMessage, labelCreate, emptyLabelTitle, emptyLabelMessage, settingsLabels, labelDefaultFolder
    case labelRemoveGroup, labelAddGroup, menuSortBy, sortByValue, sortDirection, sortAscending, sortDescending
    case sortQueue, sortName, sortProgress, sortDateAdded, sortSpeed, sortRatio, menuCompactRows, menuRegularRows
    case menuShowPieceBar, pieceBarLabel, detailPieces, detailPiecesUnavailable, detailPiecesAvailable
    case settingsTorrentFiles, settingsWatchFolder, settingsWatchFolderNote, settingsWatchFolderPath
    case settingsWatchFolderUnavailable, settingsTrashTorrentFiles, settingsTrashTorrentFilesNote, toastWatchTooLarge
    case toastWatchUnreadable, menuSaveTorrentFile, menuShareTorrentFile, toastTorrentFileSaved
    case toastTorrentTrashFailed, torrentFileErrorTitle, torrentFileNotAvailable, torrentFileUnexpected
    case settingsFinishActions, settingsVerifyAfterDownload, settingsVerifyAfterDownloadNote, settingsFinishSound
    case settingsFinishSoundNote, settingsFinishSoundNeedsNotifications, notifySeedingFinishedTitle
    case notifyVerifyFailedTitle, detailVerification, verificationRunning, verificationPieces, verificationChecksum
    case verificationSizes, verificationDamagedBytes, verificationDamagedFiles, verificationUnavailable
    case verificationFailed, verificationExpectedMatched, verificationExpectedMismatch, toastChecksumRetryTrashed
    case checksumRetryTrashFailed, settingsLabelsNote
    // Kestirmeler ve Finder hizmeti
    case intentAddLinkTitle, intentAddLinkDescription, intentLinkParameter, intentFolderParameter, intentPauseAllTitle
    case intentPauseAllDescription, intentResumeAllTitle, intentResumeAllDescription, intentAdded, intentInAddWindow
    case intentDuplicate, intentPaused, intentResumed, intentErrorEmptyLink, intentErrorUnsupportedLink
    case intentErrorFolder, intentErrorNotRunning, intentErrorAddFailed, serviceNoTorrentFiles, intentUploadTitle
    case intentUploadDescription, intentFilesParameter, intentConnectionParameter, intentUploadAsking
    case intentUploadChoose, intentUploadNothing, intentErrorNoFiles, intentErrorUploadFolder
    case intentPauseTransferTitle, intentPauseTransferDescription, intentResumeTransferTitle
    case intentResumeTransferDescription, intentTransferParameter, intentSyncNowDescription, intentSyncPairParameter
    case intentMountDescription, intentUnmountDescription, intentAltSpeedTitle, intentAltSpeedDescription
    case intentAltSpeedParameter, intentAltSpeedOn, intentAltSpeedOff, intentTransferPaused, intentTransferResumed
    case intentTransferCannotPause, intentTransferCannotResume, intentErrorTransferGone, intentSyncQueued
    case intentSyncCompare, intentMounted, intentAlreadyMounted, intentErrorMountFailed, intentUnmounted
    case intentUnmountAsking, intentErrorNotMounted, intentErrorConnectionGone, intentAltSpeedOnDone
    case intentAltSpeedOffDone, serviceNoUploadItems, uploadTargetTitle, uploadTargetNote, uploadTargetConnection
    case uploadTargetNoConnections, uploadTargetUpload, uploadTargetShowFolders
    // Başka uygulamalardan gelen bağlantılar ve tarayıcı eklentisi (madde 8)
    case serviceNoLinks, addLinksReceived, addLinksLeftOut, toastBrowserLinksRefused, toastOpenedLinksRefused
    case settingsBrowserExtension, settingsBrowserExtensionTitle, settingsBrowserExtensionNote
    case settingsBrowserExtensionShow, settingsBrowserExtensionSteps, settingsBrowserExtensionSafari
    case settingsBrowserExtensionFirefoxTitle, settingsBrowserExtensionFirefoxShow
    case settingsBrowserExtensionFirefoxSteps, settingsBrowserExtensionReady, settingsBrowserExtensionUpdated
    case settingsBrowserExtensionFailed, settingsBrowserExtensionMissing
    // Uygulama günlüğü
    case menuAppLog, appLogOpen, appLogAllMessages, appLogProblems, appLogMessageCount, appLogSearchPrompt, appLogCopy
    case appLogClear, appLogShowInFinder, appLogOpenInConsole, appLogEmptyTitle, appLogEmptyMessage, appLogNoMatches
    case appLogSelectHint, appLogNote, appLogColumnTime, appLogColumnType, appLogColumnCategory, appLogColumnProcess
    case appLogColumnMessage, appLogLevelInfo, appLogLevelWarning, appLogLevelError, appLogCategoryApp
    case appLogCategoryEngine, appLogCategoryTransfer, appLogCategoryTorrent, appLogCategoryRemote
    case appLogCategoryVolume, appLogCategoryNetwork, appLogCategorySandbox, appLogCategoryUpdate
    // Uygulama güncellemeleri (Verificator'dan uyarlandı)
    case appUpdateSection, appUpdateVersion, updateCheck, updateChecking, appUpdateAvailable, appUpdateUpToDate
    case appUpdateDownload, appUpdateNoReleases, appUpdateAvailableTitle, appUpdateUpToDateTitle
    case appUpdateNoReleasesTitle, appUpdateFailedTitle, updateAutoCheck, appUpdateDownloadAndVerify
    case appUpdateOpenInBrowser, appUpdateDownloading, appUpdateVerifiedSuccess, appUpdateVerifiedSignatureOnly
    case appUpdateMissingSignature, appUpdateVerifyFailed, appUpdateOpenInstaller
    // Motor güncellemelerini denetleme (uygulama menüsü)
    case engineUpdateTitle, updateBannerTitle, updateBannerInstalled, updateBannerInstall, updateBannerDownload
    case consentTitle, consentMessage, consentAllow, consentDeny, engineUpdateUpToDate, engineUpdateAvailable
    case engineUpdateLatest, engineUpdateFailed, engineUpdateCustomNote, engineInstallButton, engineInstallNote
    case engineInstalling, engineInstallDone, engineInstallDoneLater, engineInstallRestartNote
    case engineInstallFallbackNote, engineInstallFailedTitle, engineInstallErrorDigest, engineInstallErrorDownload
    case engineInstallErrorArchive, engineInstallErrorVersion, engineInstallErrorSigning, engineInstallErrorOther
    case engineBuildNote, engineBuildNoteCMake, engineBuilding, engineBuildCancelled, engineInstallErrorTools
    case engineInstallErrorCMake, engineInstallErrorBundle, engineInstallErrorBuild, settingsEngineManaged
    case engineUpdateOpenPages
    // Çıkmak için ⌘Q'yu basılı tutun
    case quitHoldTitle, quitHoldActive, settingsHoldToQuit, settingsHoldToQuitNote
    // Uyku ve güç
    case toastSleepPrevented, toastSleepUnverified, toastSleepRestored, sleepBadge, sleepBadgeUnverified
    case sleepBadgeHelp, sleepBadgeUnverifiedHelp, sleepBadgeDisplayKept, adviceOnBattery, adviceBatteryLow
    case adviceBatteryCritical, adviceLowPowerMode, adviceDisplaySleep, adviceLid, batteryHoldNotice
    case notifyBatteryPausedTitle, notifyBatteryPausedBody, notifyBatteryResumedTitle, notifyBatteryResumedBody
    // Hızlı Bakış ve listeden sürükleme
    case menuQuickLook, toastItemMissing, toastItemsMissing, toastItemDiskNotConnected, toastItemsDiskNotConnected
    // Bildirim düğmeleri
    case notifyActionOpen, notifyActionShowInFinder, notifyActionRetry, toastNoticeGone, toastNoticeNotFinished
    case toastNoticeNotFailed, toastNoticeCannotRetry
    // Arşivler
    case menuOpenInApp, menuExtractHereWithApp, menuOpenFolderArchiveInApp, menuExtractFolderArchivesWithApp
    case settingsExtractArchives, settingsExtractArchivesNote, settingsGatekeeperOff, toastArchiveAppFailed
    case toastArchiveServiceFailed, toastArhivarExtractFailed
    // Aktarım geçmişi (madde 72)
    case menuTransferHistory, transferHistorySearchPrompt, transferHistoryFilterAll, transferHistoryResultCompleted
    case transferHistoryResultFailed, transferHistoryResultStopped, transferHistoryResultRemoved
    case transferHistoryResultOther, transferHistoryColumnName, transferHistoryColumnResult, transferHistoryColumnSize
    case transferHistoryColumnDuration, transferHistoryColumnSpeed, transferHistoryColumnSource
    case transferHistoryColumnEnded, transferHistoryShowInFinder, transferHistoryRemoveEntry, transferHistoryClear
    case transferHistoryClearTitle, transferHistoryClearMessage, transferHistoryClearButton, transferHistoryEmptyTitle
    case transferHistoryEmptyMessage, transferHistoryNoMatchesTitle, transferHistoryNoMatchesMessage
    case transferHistoryEntryCount, transferHistoryKeep, transferHistoryNote, transferHistoryOffNote
    case transferHistoryRemovedOn, transferHistoryDataTrashed, transferHistoryPutBack, transferHistoryPutBackHelp
    case transferHistoryStartedOn, transferHistoryFailureChecksum, transferHistoryFailureDiskFull
    case transferHistoryFailureDiskWrite, transferHistoryFailureMissing, transferHistoryFailureEngine
    case transferHistoryKindLink, transferHistoryKindTorrent, transferHistoryKindServer, transferHistoryKindSync
    case transferHistoryUpload, transferHistoryFileSetAside
    // İndirme klasörü kuralları
    case settingsFolderRules, settingsFolderRulesEnabled, settingsFolderRulesEmpty, settingsFolderRulesAdd
    case settingsFolderRulesNote, folderRuleKindVideo, folderRuleKindAudio, folderRuleKindImage, folderRuleKindArchive
    case folderRuleKindDiskImage, folderRuleKindDocument, folderRuleKindApplication, folderRuleKindExtensions
    case folderRuleKindUnknown, folderRuleKind, folderRuleEnabled, folderRuleExtensionsPrompt
    case folderRuleExtensionsInvalid, folderRuleFolderHelp, folderRuleChooseFolder, folderRuleMoveUp
    case folderRuleMoveDown, folderRuleRemove, folderRuleDateSubfolders, folderRuleDateSubfoldersHelp, addFreeSpace
    case addFreeSpaceTooSmall, menuChecksum, checksumTitle, checksumCopy, checksumCopied, checksumCompare
    case checksumComparePrompt, checksumMatches, checksumDiffers, checksumFileMissing, checksumNotAFile
    case checksumUnreadable, infoServerSpace, infoSpaceUsed, infoSpaceFree, infoSpaceCapacity, infoFolderSize
    case infoComputeFolderSize, infoFolderSizeNote, infoFolderSizeValue, infoFolderSizeless, addTorrentDetails
    case addFolderRuleTag, addFolderRuleTagSome, addFolderRuleTagLater, addFolderRuleHelpOne, addFolderRuleHelpSome
    case addFolderRuleHelpLater
    // Finder Hızlı Bakış eklentisi (madde 123)
    case qlKindTorrent, qlKindMetalink, qlKindMetalinkVersion, qlFileCount, qlUnknownSizes, qlPrivate, qlPieces
    case qlPiecesValue, qlCreated, qlCreatedBy, qlInfoHash, qlComment, qlTrackers, qlWebSeeds, qlAddressesHidden
    case qlMore, qlFiles, qlNoFiles, qlChecksums, qlPieceChecksums, qlMirrors, qlPublished, qlUpdated, qlOrigin
    case qlGenerator, qlPublisher, qlDeceptiveNames, qlCannotPreview, qlTooLarge, qlUnreadable, qlDamagedTorrent
    case qlDamagedMetalink
    // Klavye kısayolları (madde 121)
    case settingsShortcuts, shortcutsCommands, shortcutsRecordHelp, shortcutsRecordPrompt, shortcutsResetOne
    case shortcutsResetAll, shortcutsNeedsModifier, shortcutsClash, shortcutsFixed, shortcutsFixedNote
    case shortcutsFixedAppNote, shortcutKeySpace, shortcutsIntents, shortcutsIntentsNote, shortcutFixedSettings
    case shortcutFixedHide, shortcutFixedHideOthers, shortcutFixedQuit, shortcutFixedCloseWindow
    case shortcutFixedMinimize, shortcutFixedFullScreen, shortcutFixedUndo, shortcutFixedRedo, shortcutFixedCut
    case shortcutFixedCopy, shortcutFixedPaste, shortcutFixedSelectAll
    // İzinler (madde 450)
    case permissionNotificationsTitle, permissionNotificationsAffected, permissionAffectsTransfers
    case permissionAffectsSound, permissionAffectsVolumes, permissionAffectsDock, permissionNotificationsAllow
    case permissionNotificationsMoveApp, permissionOpenSettings, permissionLater, settingsPermissionsSection
    case settingsPermissionNotifications, permissionStatusAllowed, permissionStatusNotAllowed
    case permissionStatusNotAsked, permissionBadgesOffTitle, permissionDockHiddenByBadges, settingsPermissionsNote
    // Ayarları taşıma ve tanılama raporu (madde 84, 118)
    case settingsTransferTitle, settingsTransferNote, settingsExportButton, settingsImportEllipsis
    case settingsExportFileName, settingsExportFailed, settingsExportDone, settingsImportFailed
    case settingsImportNotSettings, settingsImportVersion, settingsImportTooLarge, settingsImportTitle
    case settingsImportSummary, settingsImportRemoved, settingsImportModeLabel, settingsImportModeMerge
    case settingsImportModeReplace, settingsImportModeMergeNote, settingsImportModeReplaceNote
    case settingsImportMissingTitle, settingsImportMissingNote, settingsImportRejectedTitle, settingsRejectUnknown
    case settingsRejectNever, settingsRejectInvalidValue, settingsRejectInvalidEntry, settingsRejectNotAbsolute
    case settingsRejectProtected, settingsImportButton, settingsImportDone, menuDiagnosticReport, diagnosticsTitle
    case diagnosticsNote, diagnosticsSave, diagnosticsFileName, diagnosticsSaveFailed
    // Bitince diski çıkar ve Mac'i uyut (madde 80, 101)
    case settingsWhenDoneSection, settingsEjectDisk, settingsEjectNoDisk, settingsEjectNote, settingsSleepWhileSeeding
    case settingsEjectStopsSeeding, unmountRefusedReason, toastDiskEjected, notifyEjectFailedTitle
    case notifyEjectFailedBody, menuSleepWhenDone, sleepArmedNotice, sleepCountdownNotice, sleepNowButton
    case notifySleepTitle, notifySleepBody, toastSleepFailed, menuShutDownWhenDone, menuQuitWhenDone
    case shutDownArmedNotice, quitArmedNotice, shutDownCountdownNotice, quitCountdownNotice, shutDownNowButton
    case quitNowButton, notifyShutDownTitle, notifyShutDownBody, notifyQuitTitle, notifyQuitBody, toastShutDownFailed
    // Eşitleme yedeklerine göz atma (madde 104)
    case syncBrowseBackups, syncBackupsTitle, syncBackupsBrowse, syncBackupsCompare, syncBackupsSearch
    case syncBackupsNote, syncBackupsCompareNote, syncBackupsEmpty, syncBackupsSearchNone, syncBackupsHit
    case syncBackupsTruncated, syncBackupsShowVersions, syncBackupsBack, syncBackupsVersionsTitle, syncBackupsRestore
    case syncBackupsRestoreTo, syncBackupsOlder, syncBackupsNewer, syncBackupsAdded, syncBackupsChanged
    case syncBackupsRemoved, syncBackupsSame, syncBackupsNeedsTwo, syncBackupsSameNameSubtitle
    case syncBackupsSourceMissing, syncBackupsFolderMissing, syncBackupsSourceMac, syncBackupsSourceServer
    case syncBackupsServerNote, syncBackupsServerFailed
    // Kuyruğu beklet, sonra duraklat, aktarım başına hız sınırı (madde 105, 106, 112)
    case menuHoldQueue, queueHeldNotice, queueReleaseButton, noteHeldInQueue, noteWaitingForServer, menuPauseLater
    case menuCancelScheduledPause, pauseLaterTitle, pauseLaterAll, pauseLaterSelected, pauseLaterAtTime
    case pauseLaterAfter, pauseLaterMinutes, pauseLaterSchedule, pauseLaterNote, menuResumeLater
    case menuCancelScheduledResume, resumeLaterTitle, resumeLaterAll, resumeLaterNote, scheduledResumeAllNotice
    case scheduledResumeSelectedNotice, notifyScheduledResumeTitle, notifyScheduledResumeBody, scheduledPauseAllNotice
    case scheduledPauseSelectedNotice, notifyScheduledPauseTitle, notifyScheduledPauseBody, menuItemSpeedLimit
    case itemLimitTitle, itemLimitToggle, itemLimitApply, itemLimitServerNote, detailSpeedLimit, itemLimitNone
    // Zaman çizelgesi, açılışta sürdürme ve yeniden doğrulama (madde 107–109)
    case detailTimeline, timelineAdded, timelineStarted, timelinePaused, timelineInterrupted, timelineWaitingForDisk
    case timelineCompleted, timelineFailed, timelineStopped, timelineVerified, timelineVerificationDamaged
    case timelineVerificationFailed, timelineRestarted, timelineResumedAtLaunch, settingsResumeInterrupted
    case settingsResumeInterruptedNote, toastResumedAtLaunch, menuVerifyAgain, menuRemoveServerPartials
    case toastVerifyAgainWaits
    // Finder tarzı tuşlar ve bırakmalar (madde 122, 126, 127, 128, 131, 134)
    case settingsRevealAfterDownload, settingsRevealAfterDownloadNote, settingsConfirmDropUploads
    case settingsSameNameDefault, settingsSameNameDefaultNote, settingsTrashUploaded, settingsTrashUploadedNote
    case trashUploadedConfirmTitle, trashUploadedConfirmMessage, trashUploadedConfirmButton, uploadDropConfirmTitle
    case uploadDropConfirmMessage, uploadDropFolderFailed, dropOrdinaryTitle, dropOrdinaryMessage
    case dropOrdinaryUploadMessage
    // Ayarları açma, yardım, kısayolsuz komutlar ve kullanıcı bilgili bağlantılar (madde 130, 133, 142, 241)
    case buttonOpenSettings, menuHelp, helpIntro, helpAddTitle, helpAddBody, helpTorrentsTitle, helpTorrentsBody
    case helpServersTitle, helpServersBody, helpOtherAppsTitle, helpOtherAppsBody, helpShortcutsTitle
    case helpShortcutsBody, helpSafetyTitle, helpSafetyBody, shortcutsNone, addLinksCredentialsMark
    case addLinksCredentialsHelp
    // Klasör önizlemesi ve FAT/exFAT benzer adları (madde 115, 390, 420)
    case browserPreviewDownload, browserPreviewUpload, folderPreviewUpload, folderPreviewTitle, folderPreviewFiles
    case folderPreviewSkipped, folderPreviewNothingSkipped, folderPreviewTooLarge, folderPreviewCapped
    case folderPreviewClashes, syncPortablePlainName
}
