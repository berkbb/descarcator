// SPDX-License-Identifier: GPL-3.0-only
import DescarcatorShared
import Foundation

/// Yeni Bağlantı sayfasının kullandığı rclone arka uçları. Menüde arka uçlar değil profiller (`ConnectionProfile`)
/// gösterilir: aynı arka uç birden çok profile hazır değerlerle hizmet eder (FTP ve FTP-SSL, WebDAV ve Nextcloud…).
/// OAuth hizmetlerinde (Google Drive, OneDrive, Dropbox, Box, pCloud, Google Cloud Storage) kullanıcı tarayıcıda oturum
/// açar; rclone'un etkileşimsiz yapılandırma adımları uygulamada sorulur (`RcloneClient.beginRemoteSetup`). iCloud
/// Drive ve Proton Drive da aynı adım adım akışla kurulur (doğrulama kodu sorusu, kök listelenmeden kaydedilmez).
public enum ConnectionKind: String, CaseIterable, Identifiable, Sendable {
    case sftp
    case ftp
    case webdav
    case s3
    case smb
    case http
    case drive
    case onedrive
    case dropbox
    case box
    case pcloud
    case gcs
    case azureblob
    case b2
    case swift
    case filescom
    case iclouddrive
    case protondrive

    public var id: String { rawValue }

    /// rclone arka uç adı (yapılandırmadaki `type`).
    public var backend: String {
        switch self {
        case .gcs: "google cloud storage"
        default: rawValue
        }
    }

    /// Tarayıcıda oturum açılan (OAuth) hizmet. Google Cloud Storage'ın hizmet hesabı profili tarayıcı kullanmaz.
    public var usesBrowserSignIn: Bool {
        switch self {
        case .drive, .onedrive, .dropbox, .box, .pcloud, .gcs: true
        default: false
        }
    }
}

/// Bağlantı profili (Cyberduck'ın `.cyberduckprofile` karşılığı): bir rclone arka ucu ve bir sağlayıcı için hazır
/// değerler. Yeni Bağlantı sayfasının Tür menüsü profillerden oluşur; S3 uyumlu sağlayıcıların her biri ayrı bir
/// profildir (`provider` rclone'daki adıdır, uç nokta ve bölge önerileri rclone'un `config/providers` verisinden gelir).
public struct ConnectionProfile: Identifiable, Hashable, Sendable {
    public enum Group: Int, CaseIterable, Sendable {
        case fileTransfer, objectStorage, cloudDrive, s3Compatible
    }

    public let id: String
    public let kind: ConnectionKind
    /// Gösterilen ad (protokol ve ürün adları her dilde aynıdır).
    public let name: String
    /// Genel girişlerde ad yerine çevrilen metin ("Başka bir S3 uyumlu depolama").
    public let nameKey: LKey?
    public let group: Group
    /// Formda sırasıyla gösterilen alanlar.
    public let fields: [ConnectionField]
    public let required: Set<ConnectionField>
    /// Önceden doldurulan, değiştirilebilir değerler (kapı numarası).
    public let defaults: [ConnectionField: String]
    /// Her zaman gönderilen rclone değerleri (`provider`, `vendor`, `explicit_tls`).
    public let fixed: [String: String]
    /// Nextcloud ve ownCloud: WebDAV adresi sunucu adresinden ve kullanıcı adından kurulur ("%@" kullanıcı adıdır).
    public let davPath: String?
    public let documentation: URL
    public let systemImage: String
    /// Bağlantının nasıl kurulduğu.
    public let signIn: SignIn
    /// Alan adlarının bu profildeki karşılıkları (ör. B2'de "Hesap" yerine "Uygulama anahtarı kimliği").
    public let titles: [ConnectionField: LKey]
    /// rclone seçenek adlarının bu profildeki karşılıkları (ör. Proton Drive'da kullanıcı adı `username`).
    public let parameterNames: [ConnectionField: String]

    public enum SignIn: Sendable {
        /// Değerler yazılır, bağlantı hemen kaydedilir.
        case none
        /// Tarayıcıda oturum açılır (OAuth).
        case browser
        /// rclone'un adım adım akışı (ör. doğrulama kodu sorusu); kök listelenmeden kaydedilmez.
        case steps
    }

    init(id: String, kind: ConnectionKind, name: String, nameKey: LKey? = nil, group: Group, fields: [ConnectionField],
         required: Set<ConnectionField> = [], defaults: [ConnectionField: String] = [:], fixed: [String: String] = [:],
         davPath: String? = nil, documentation: String, systemImage: String, signIn: SignIn? = nil,
         titles: [ConnectionField: LKey] = [:], parameterNames: [ConnectionField: String] = [:]) {
        self.id = id
        self.kind = kind
        self.name = name
        self.nameKey = nameKey
        self.group = group
        self.fields = fields
        self.required = required
        self.defaults = defaults
        self.fixed = fixed
        self.davPath = davPath
        self.documentation = URL(string: documentation)!
        self.systemImage = systemImage
        self.signIn = signIn ?? (kind.usesBrowserSignIn ? .browser : .none)
        self.titles = titles
        self.parameterNames = parameterNames
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var usesBrowserSignIn: Bool { signIn == .browser }

    /// Bağlantı rclone'un adım adım akışıyla kurulur (tarayıcı ya da doğrulama kodu): oturum bilgileri yapılandırmaya
    /// yazıldığı için önce yapılandırma şifrelenir, düzenlemede yalnızca ad ve başlangıç klasörü değişir.
    public var usesSetupFlow: Bool { signIn != .none }

    /// Alanın rclone seçenek adı.
    public func parameter(for field: ConnectionField) -> String { parameterNames[field] ?? field.parameter }

    /// FTP sunucularında anonim oturum ("anonymous" kullanıcısı).
    public var allowsAnonymous: Bool { kind == .ftp }

    /// Hizmetin genel yardım sayfası (`documentation` istemci kimliği bölümüne gidebilir; bu sayfanın başına gider).
    /// Yeni Bağlantı sayfasının ilk adımındaki "… oturum açma hakkında" bağlantısı bunu açar.
    public var helpPage: URL {
        guard var components = URLComponents(url: documentation, resolvingAgainstBaseURL: false) else { return documentation }
        components.fragment = nil
        return components.url ?? documentation
    }

    /// S3 profillerinde rclone sağlayıcı adı ("AWS", "Cloudflare"…).
    public var s3Provider: String? { kind == .s3 ? fixed["provider"] : nil }

    // MARK: Dosya aktarımı

    public static let ftp = ConnectionProfile(
        id: "ftp", kind: .ftp, name: "FTP", group: .fileTransfer, fields: [.host, .port, .user, .password],
        required: [.host], defaults: [.port: "21"], documentation: "https://rclone.org/ftp/", systemImage: "server.rack")
    public static let ftps = ConnectionProfile(
        id: "ftps", kind: .ftp, name: "FTP-SSL (Explicit AUTH TLS)", group: .fileTransfer, fields: [.host, .port, .user, .password],
        required: [.host], defaults: [.port: "21"], fixed: ["explicit_tls": "true"], documentation: "https://rclone.org/ftp/",
        systemImage: "lock.shield")
    public static let sftp = ConnectionProfile(
        id: "sftp", kind: .sftp, name: "SFTP", group: .fileTransfer, fields: [.host, .port, .user, .password, .keyFile],
        required: [.host], defaults: [.port: "22"], documentation: "https://rclone.org/sftp/", systemImage: "server.rack")
    public static let webdav = ConnectionProfile(
        id: "webdav", kind: .webdav, name: "WebDAV", group: .fileTransfer, fields: [.url, .vendor, .user, .password],
        required: [.url], documentation: "https://rclone.org/webdav/", systemImage: "globe")
    public static let smb = ConnectionProfile(
        id: "smb", kind: .smb, name: "SMB", group: .fileTransfer, fields: [.host, .port, .user, .password, .domain],
        required: [.host], defaults: [.port: "445"], documentation: "https://rclone.org/smb/", systemImage: "server.rack")
    public static let http = ConnectionProfile(
        id: "http", kind: .http, name: "HTTP", group: .fileTransfer, fields: [.url], required: [.url],
        documentation: "https://rclone.org/http/", systemImage: "globe")

    // MARK: Nesne depolama

    /// Yeni yüklemeler ve kovalar için varsayılanlar (Cyberduck'taki gibi); sağlayıcıda geçerli olmayanlar gösterilmez.
    public static let s3UploadDefaults: [ConnectionField] = [.bucketLocation, .storageClass, .serverSideEncryption, .acl, .bucketACL]
    public static let gcsUploadDefaults: [ConnectionField] = [.bucketLocation, .storageClass, .acl, .bucketACL]
    /// GCS'de aynı alanların rclone adları.
    static let gcsParameterNames: [ConnectionField: String] = [.bucketLocation: "location", .acl: "object_acl"]

    public static let amazonS3 = ConnectionProfile(
        id: "s3", kind: .s3, name: "Amazon S3", group: .objectStorage, fields: [.accessKey, .secretKey, .region, .endpoint] + s3UploadDefaults,
        required: [.accessKey, .secretKey], fixed: ["provider": "AWS"], documentation: "https://rclone.org/s3/", systemImage: "cloud")

    /// rclone v1.76.0'ın S3 sağlayıcıları (AWS ve "Other" dışında), rclone'daki adları ve açıklamalarıyla. Paketteki
    /// rclone'un listesiyle birebir aynı olduğu canlı bir testle denetlenir.
    static let s3ProviderNames: [(provider: String, name: String)] = [
        ("Alibaba", "Alibaba Cloud Object Storage System (OSS)"),
        ("ArvanCloud", "Arvan Cloud Object Storage (AOS)"),
        ("Autonomys", "Autonomys Auto Drive"),
        ("BizflyCloud", "Bizfly Cloud Simple Storage"),
        ("Cellar", "Clever Cloud Cellar Object Storage"),
        ("Ceph", "Ceph Object Storage"),
        ("ChinaMobile", "China Mobile Ecloud Elastic Object Storage (EOS)"),
        ("Cloudflare", "Cloudflare R2 Storage"),
        ("Cubbit", "Cubbit DS3 Object Storage"),
        ("DigitalOcean", "DigitalOcean Spaces"),
        ("Dreamhost", "Dreamhost DreamObjects"),
        ("Exaba", "Exaba Object Storage"),
        ("Fastly", "Fastly Object Storage"),
        ("FileLu", "FileLu S5 (S3-Compatible Object Storage)"),
        ("FlashBlade", "Pure Storage FlashBlade Object Storage"),
        ("GCS", "Google Cloud Storage"),
        ("HCP", "Hitachi Content Platform (HCP)"),
        ("Hetzner", "Hetzner Object Storage"),
        ("HuaweiOBS", "Huawei Object Storage Service"),
        ("IBMCOS", "IBM COS S3"),
        ("IDrive", "IDrive e2"),
        ("ImpossibleCloud", "Impossible Cloud Object Storage"),
        ("Infomaniak", "Infomaniak Swiss Backup"),
        ("Intercolo", "Intercolo Object Storage"),
        ("IONOS", "IONOS Cloud"),
        ("Leviia", "Leviia Object Storage"),
        ("Liara", "Liara Object Storage"),
        ("Linode", "Linode Object Storage"),
        ("LyveCloud", "Seagate Lyve Cloud"),
        ("Magalu", "Magalu Object Storage"),
        ("Mega", "MEGA S4 Object Storage"),
        ("Minio", "Minio Object Storage"),
        ("Neon", "Neon Object Storage"),
        ("Netease", "Netease Object Storage (NOS)"),
        ("Outscale", "OUTSCALE Object Storage (OOS)"),
        ("OVHcloud", "OVHcloud Object Storage"),
        ("Petabox", "Petabox Object Storage"),
        ("Qiniu", "Qiniu Object Storage (Kodo)"),
        ("Rabata", "Rabata Cloud Storage"),
        ("RackCorp", "RackCorp Object Storage"),
        ("Rclone", "Rclone S3 Server"),
        ("RelAix", "RelAix.Storage"),
        ("Scaleway", "Scaleway Object Storage"),
        ("Scality", "Scality (RING / ARTESCA)"),
        ("SeaweedFS", "SeaweedFS S3"),
        ("Selectel", "Selectel Object Storage"),
        ("Servercore", "Servercore Object Storage"),
        ("SpectraLogic", "Spectra Logic Black Pearl"),
        ("Storj", "Storj (S3 Compatible Gateway)"),
        ("Synology", "Synology C2 Object Storage"),
        ("TencentCOS", "Tencent Cloud Object Storage (COS)"),
        ("US3", "US3 Object Storage"),
        ("Wasabi", "Wasabi Object Storage"),
        ("Zadara", "Zadara Object Storage"),
        ("Zata", "Zata (S3 compatible Gateway)"),
        ("ZeroServices", "Zero Services GmbH (ZERO-Z3)"),
    ]

    static func s3Compatible(_ provider: String, name: String, nameKey: LKey? = nil) -> ConnectionProfile {
        ConnectionProfile(
            id: "s3.\(provider)", kind: .s3, name: name, nameKey: nameKey, group: .s3Compatible,
            fields: [.accessKey, .secretKey, .endpoint, .region] + s3UploadDefaults, required: [.accessKey, .secretKey, .endpoint],
            fixed: ["provider": provider], documentation: "https://rclone.org/s3/", systemImage: "cloud")
    }

    /// S3 uyumlu sağlayıcılar (Tür menüsünde alt menü), en sonda genel "başka bir sağlayıcı".
    public static let s3Providers: [ConnectionProfile] = s3ProviderNames.map { s3Compatible($0.provider, name: $0.name) }
        + [s3Compatible("Other", name: "Other", nameKey: .connectionS3Other)]

    // MARK: Bulut sürücüler

    public static let dropbox = ConnectionProfile(
        id: "dropbox", kind: .dropbox, name: "Dropbox", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/dropbox/#get-your-own-dropbox-app-id", systemImage: "icloud")
    public static let googleDrive = ConnectionProfile(
        id: "drive", kind: .drive, name: "Google Drive", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/drive/#making-your-own-client-id", systemImage: "icloud")
    /// Google Cloud Console'da kimlik bilgileri (kendi OAuth istemcisini oluşturmak için).
    public static let googleCloudCredentials = URL(string: "https://console.cloud.google.com/apis/credentials")!
    public static let oneDrive = ConnectionProfile(
        id: "onedrive", kind: .onedrive, name: "Microsoft OneDrive", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/onedrive/#getting-your-own-client-id-and-key", systemImage: "icloud")
    /// OneDrive arka ucu; oturum açtıktan sonraki soruda SharePoint sitesi seçilir.
    public static let sharePoint = ConnectionProfile(
        id: "sharepoint", kind: .onedrive, name: "Microsoft SharePoint", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/onedrive/#getting-your-own-client-id-and-key", systemImage: "building.2")
    public static let nextcloud = ConnectionProfile(
        id: "nextcloud", kind: .webdav, name: "Nextcloud", group: .cloudDrive, fields: [.host, .user, .password],
        required: [.host, .user], fixed: ["vendor": "nextcloud"], davPath: "/remote.php/dav/files/%@/",
        documentation: "https://rclone.org/webdav/#nextcloud", systemImage: "cloud")
    public static let ownCloud = ConnectionProfile(
        id: "owncloud", kind: .webdav, name: "ownCloud", group: .cloudDrive, fields: [.host, .user, .password],
        required: [.host, .user], fixed: ["vendor": "owncloud"], davPath: "/remote.php/dav/files/%@/",
        documentation: "https://rclone.org/webdav/#owncloud", systemImage: "cloud")
    public static let box = ConnectionProfile(
        id: "box", kind: .box, name: "Box", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/box/", systemImage: "icloud")
    public static let pCloud = ConnectionProfile(
        id: "pcloud", kind: .pcloud, name: "pCloud", group: .cloudDrive, fields: [.clientID, .clientSecret],
        documentation: "https://rclone.org/pcloud/", systemImage: "icloud")
    /// Apple ID ve parola; Apple'ın gönderdiği doğrulama kodu rclone'un `config_2fa` sorusunda girilir.
    public static let iCloudDrive = ConnectionProfile(
        id: "iclouddrive", kind: .iclouddrive, name: "iCloud Drive", group: .cloudDrive, fields: [.appleID, .password],
        required: [.appleID, .password], documentation: "https://rclone.org/iclouddrive/", systemImage: "icloud", signIn: .steps,
        parameterNames: [.password: "password"])
    /// Kullanıcı adı ve parola; iki adımlı doğrulama kodu bağlantı denenirken bir kez kullanılır.
    public static let protonDrive = ConnectionProfile(
        id: "protondrive", kind: .protondrive, name: "Proton Drive", group: .cloudDrive,
        fields: [.user, .password, .twoFactor, .mailboxPassword], required: [.user, .password],
        documentation: "https://rclone.org/protondrive/", systemImage: "lock.icloud", signIn: .steps,
        parameterNames: [.user: "username", .password: "password"])
    public static let filesCom = ConnectionProfile(
        id: "filescom", kind: .filescom, name: "Files.com", group: .cloudDrive, fields: [.site, .user, .password, .apiKey],
        required: [.site], documentation: "https://rclone.org/filescom/", systemImage: "folder.badge.person.crop",
        parameterNames: [.user: "username", .password: "password"])

    // MARK: Nesne depolama (S3 dışı)

    /// Google hesabıyla tarayıcıda oturum açılır (Descarcator'ın Google kaydı, yoksa rclone'unki ya da kendi kimliği).
    public static let googleCloudStorage = ConnectionProfile(
        id: "gcs", kind: .gcs, name: "Google Cloud Storage", group: .objectStorage,
        fields: [.projectNumber, .clientID, .clientSecret] + gcsUploadDefaults,
        documentation: "https://rclone.org/googlecloudstorage/", systemImage: "cloud", parameterNames: gcsParameterNames)
    /// Hizmet hesabının JSON anahtar dosyasıyla (tarayıcı yok).
    public static let googleCloudStorageServiceAccount = ConnectionProfile(
        id: "gcs.serviceaccount", kind: .gcs, name: "Google Cloud Storage", nameKey: .profileGCSServiceAccount, group: .objectStorage,
        fields: [.serviceAccountFile, .projectNumber] + gcsUploadDefaults, required: [.serviceAccountFile],
        documentation: "https://rclone.org/googlecloudstorage/#service-account-support", systemImage: "cloud", signIn: SignIn.none,
        parameterNames: gcsParameterNames)
    public static let azureBlob = ConnectionProfile(
        id: "azureblob", kind: .azureblob, name: "Microsoft Azure Blob Storage", group: .objectStorage, fields: [.account, .key, .endpoint],
        required: [.account, .key], documentation: "https://rclone.org/azureblob/", systemImage: "cloud",
        titles: [.account: .fieldAzureAccount, .key: .fieldAzureKey])
    /// Paylaşılan erişim imzası (SAS) adresiyle: hesap anahtarı gerekmez.
    public static let azureBlobSAS = ConnectionProfile(
        id: "azureblob.sas", kind: .azureblob, name: "Microsoft Azure Blob Storage", nameKey: .profileAzureSAS, group: .objectStorage,
        fields: [.sasURL], required: [.sasURL], documentation: "https://rclone.org/azureblob/", systemImage: "cloud")
    public static let backblazeB2 = ConnectionProfile(
        id: "b2", kind: .b2, name: "Backblaze B2", group: .objectStorage, fields: [.account, .key], required: [.account, .key],
        documentation: "https://rclone.org/b2/", systemImage: "cloud", titles: [.account: .fieldB2KeyID, .key: .fieldB2Key])
    /// OpenStack Swift, Keystone 2 (v2.0) kimlik doğrulaması.
    public static let swiftKeystone2 = ConnectionProfile(
        id: "swift.keystone2", kind: .swift, name: "OpenStack Swift (Keystone 2)", group: .objectStorage,
        fields: [.authURL, .user, .key, .tenant, .region], required: [.authURL, .user, .key], fixed: ["auth_version": "2"],
        documentation: "https://rclone.org/swift/", systemImage: "cloud", titles: [.key: .fieldSwiftKey])
    /// OpenStack Swift, Keystone 3: kullanıcı ve proje etki alanlarıyla.
    public static let swiftKeystone3 = ConnectionProfile(
        id: "swift.keystone3", kind: .swift, name: "OpenStack Swift (Keystone 3)", group: .objectStorage,
        fields: [.authURL, .user, .key, .tenant, .domain, .tenantDomain, .region], required: [.authURL, .user, .key],
        defaults: [.domain: "Default", .tenantDomain: "Default"], fixed: ["auth_version": "3"],
        documentation: "https://rclone.org/swift/", systemImage: "cloud", titles: [.key: .fieldSwiftKey, .domain: .fieldUserDomain])
    /// Rackspace Cloud Files (ABD): rclone'un önerdiği kimlik doğrulama adresi.
    public static let rackspaceUS = ConnectionProfile(
        id: "swift.rackspace", kind: .swift, name: "Rackspace Cloud Files (US)", group: .objectStorage, fields: [.user, .key, .region],
        required: [.user, .key], fixed: ["auth": rackspaceAuth], documentation: "https://rclone.org/swift/", systemImage: "cloud",
        titles: [.key: .fieldRackspaceKey])
    static let rackspaceAuth = "https://auth.api.rackspacecloud.com/v1.0"

    // MARK: Menü

    /// Tür menüsünün bölümleri (Cyberduck'taki sırayla); S3 uyumlu sağlayıcılar nesne depolama bölümünde alt menüdür.
    public static let menuSections: [[ConnectionProfile]] = [
        [ftp, ftps, sftp, webdav, smb, http],
        [amazonS3, googleCloudStorage, googleCloudStorageServiceAccount, azureBlob, azureBlobSAS, backblazeB2,
         swiftKeystone2, swiftKeystone3, rackspaceUS],
        [dropbox, googleDrive, oneDrive, sharePoint, nextcloud, ownCloud, box, pCloud, iCloudDrive, protonDrive, filesCom],
    ]

    public static let all: [ConnectionProfile] = menuSections.flatMap { $0 } + s3Providers

    /// Yapılandırmadaki bir bağlantının profili (`type` ve bölüm değerlerinden); Descarcator'ın tanımadığı arka uçlarda nil.
    public static func matching(type: String, values: [String: String]) -> ConnectionProfile? {
        guard let kind = ConnectionKind.allCases.first(where: { $0.backend == type }) else { return nil }
        let flag = { (key: String) in values[key]?.lowercased() == "true" }
        switch kind {
        case .s3:
            let provider = values["provider"] ?? "AWS"
            if provider == "AWS" { return amazonS3 }
            return s3Providers.first { $0.s3Provider == provider } ?? s3Providers.last
        case .ftp:
            return flag("explicit_tls") ? ftps : ftp
        case .webdav:
            let url = values["url"] ?? ""
            guard url.contains("/remote.php/dav/files/") else { return webdav }
            switch values["vendor"] {
            case "nextcloud": return nextcloud
            case "owncloud": return ownCloud
            default: return webdav
            }
        case .onedrive:
            return values["drive_type"] == "documentLibrary" ? sharePoint : oneDrive
        case .gcs:
            let serviceAccount = ["service_account_file", "service_account_credentials"].contains { values[$0]?.isEmpty == false }
            return serviceAccount ? googleCloudStorageServiceAccount : googleCloudStorage
        case .azureblob:
            return values["sas_url"]?.isEmpty == false ? azureBlobSAS : azureBlob
        case .swift:
            if values["auth"] == rackspaceAuth { return rackspaceUS }
            return values["auth_version"] == "2" ? swiftKeystone2 : swiftKeystone3
        default:
            return standard(kind)
        }
    }

    /// Arka ucun varsayılan profili.
    public static func standard(_ kind: ConnectionKind) -> ConnectionProfile {
        switch kind {
        case .sftp: sftp
        case .ftp: ftp
        case .webdav: webdav
        case .s3: amazonS3
        case .smb: smb
        case .http: http
        case .drive: googleDrive
        case .onedrive: oneDrive
        case .dropbox: dropbox
        case .box: box
        case .pcloud: pCloud
        case .gcs: googleCloudStorage
        case .azureblob: azureBlob
        case .b2: backblazeB2
        case .swift: swiftKeystone3
        case .filescom: filesCom
        case .iclouddrive: iCloudDrive
        case .protondrive: protonDrive
        }
    }
}

/// Bağlantı alanları; `parameter` rclone'daki adıdır.
public enum ConnectionField: String, CaseIterable, Identifiable, Sendable {
    case host, port, user, password, keyFile, url, vendor, accessKey, secretKey, region, endpoint, domain
    case clientID, clientSecret
    case account, key, sasURL, authURL, tenant, tenantDomain, site, apiKey, appleID, twoFactor, mailboxPassword
    case projectNumber, serviceAccountFile
    /// Yeni yüklemeler için varsayılanlar (S3 ve Google Cloud Storage; "Gelişmiş" bölümünde).
    case bucketLocation, storageClass, serverSideEncryption, acl, bucketACL

    public var id: String { rawValue }

    public var parameter: String {
        switch self {
        case .host: "host"
        case .port: "port"
        case .user: "user"
        case .password: "pass"
        case .keyFile: "key_file"
        case .url: "url"
        case .vendor: "vendor"
        case .accessKey: "access_key_id"
        case .secretKey: "secret_access_key"
        case .region: "region"
        case .endpoint: "endpoint"
        case .domain: "domain"
        case .clientID: "client_id"
        case .clientSecret: "client_secret"
        case .account: "account"
        case .key: "key"
        case .sasURL: "sas_url"
        case .authURL: "auth"
        case .tenant: "tenant"
        case .tenantDomain: "tenant_domain"
        case .site: "site"
        case .apiKey: "api_key"
        case .appleID: "apple_id"
        case .twoFactor: "2fa"
        case .mailboxPassword: "mailbox_password"
        case .projectNumber: "project_number"
        case .serviceAccountFile: "service_account_file"
        case .bucketLocation: "location_constraint"
        case .storageClass: "storage_class"
        case .serverSideEncryption: "server_side_encryption"
        case .acl: "acl"
        case .bucketACL: "bucket_acl"
        }
    }

    /// Yeni yüklemeler ve kovalar için varsayılan; formda açılıp kapanan bir bölümde gösterilir.
    public var isUploadDefault: Bool { [.bucketLocation, .storageClass, .serverSideEncryption, .acl, .bucketACL].contains(self) }

    /// Gösterilmeyen, düzenlemede boş bırakılırsa değişmeyen değerler.
    public var isSecret: Bool {
        [.password, .secretKey, .clientSecret, .key, .sasURL, .apiKey, .mailboxPassword].contains(self)
    }

    /// Bir dosya seçilerek doldurulan alanlar.
    public var isFile: Bool { self == .keyFile || self == .serviceAccountFile }

    /// Seçenekli alanların değerleri (rclone adları).
    public var choices: [String]? {
        switch self {
        case .vendor: ["other", "nextcloud", "owncloud", "sharepoint", "fastmail", "rclone"]
        default: nil
        }
    }
}

/// Bağlantı düzenlemesinin yazılacak hâli: bölümün tüm değerleri (yapılandırmadaki biçimde, `noObscure` ile yazılır) ve
/// kullanıcının yeni yazdığı gizli değerler (düz metin; rclone parola türündekileri gizleyerek ayrıca yazar).
public struct ConnectionEdit: Equatable, Sendable {
    public var values: [String: String]
    public var secrets: [String: String]

    public init(values: [String: String], secrets: [String: String] = [:]) {
        self.values = values
        self.secrets = secrets
    }
}

/// Yeni bağlantı taslağı ve doğrulaması.
public struct ConnectionDraft: Equatable, Sendable {
    public var name: String
    public var profile: ConnectionProfile
    public var values: [ConnectionField: String]
    /// Tarayıcının açılışta gösterdiği klasör (rclone parametresi değildir; uygulama ayarlarında saklanır).
    public var startFolder: String
    /// FTP: anonim oturum (kullanıcı adı ve parola alanları kullanılmaz).
    public var isAnonymous: Bool

    public var kind: ConnectionKind { profile.kind }

    public init(name: String = "", profile: ConnectionProfile = .sftp, values: [ConnectionField: String] = [:],
                startFolder: String = "", isAnonymous: Bool = false) {
        self.name = name
        self.profile = profile
        self.values = values
        self.startFolder = startFolder
        self.isAnonymous = isAnonymous
    }

    /// Anonim FTP oturumunun kullanıcı adı ve parolası (rclone belgesindeki gibi; parola rclone'da gizlenir).
    public static let anonymousUser = "anonymous"

    /// Anonim oturumda kullanıcı adı ve parola alanları gösterilmez ve gönderilmez.
    public func isHidden(_ field: ConnectionField) -> Bool {
        isAnonymous && profile.allowsAnonymous && (field == .user || field == .password)
    }

    /// Tür değişince önceki türün hazır değeri olarak kalmış alanlar yeni türün hazır değerini alır (SFTP'nin 22'si FTP'de
    /// 21 olur), yeni türde hazır değer yoksa boşalır; kullanıcının yazdığı başka bir değer yerinde kalır. Yoksa FTP
    /// bağlantısı 22. kapıyla kaydedilir ve sunucu yanıt vermediği için tarayıcı dakikalarca bekler.
    public mutating func replaceDefaults(of previous: ConnectionProfile) {
        guard previous != profile else { return }
        for (field, value) in previous.defaults where values[field] == value { values[field] = profile.defaults[field] }
    }

    /// Yapılandırmadaki bir bağlantının düzenleme taslağı (gizli alanlar boş kalır: boş bırakılan gizli alan değişmez).
    /// Descarcator'ın tanımadığı arka uçlarda nil.
    public static func editing(name: String, section: [String: String], startFolder: String = "") -> ConnectionDraft? {
        guard let type = section["type"], let profile = ConnectionProfile.matching(type: type, values: section) else { return nil }
        var draft = ConnectionDraft(name: name, profile: profile, startFolder: startFolder)
        for field in profile.fields where !field.isSecret {
            if let value = section[profile.parameter(for: field)], !value.isEmpty { draft.values[field] = value }
        }
        if profile.davPath != nil, let url = section["url"], let range = url.range(of: "/remote.php/") {
            draft.values[.host] = String(url[..<range.lowerBound])
            draft.values[.user] = section["user"]
        }
        if profile.allowsAnonymous, section["user"] == anonymousUser {
            draft.isAnonymous = true
            draft.values[.user] = nil
        }
        return draft
    }

    /// Ad çakışmasız bir kopya adı: "ev-nas 2", "ev-nas 3"… (rclone adı en çok 64 karakter).
    public static func copyName(of name: String, existing: Set<String>) -> String {
        for number in 2...10_000 {
            let suffix = " \(number)"
            let candidate = String(name.prefix(64 - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !existing.contains(candidate) { return candidate }
        }
        return String(UUID().uuidString.prefix(8))
    }

    /// Var olan bölümün düzenlenmiş hâli. Formda olmayan anahtarlar (rclone'un kendi yazdıkları, belirteçler) korunur,
    /// boş bırakılan gizli alanlar değişmez, boşaltılan alanlar silinir, önceki profilin sabit değerleri yenisininkilerle
    /// değişir. Tarayıcıda oturum açılan ve tanınmayan bağlantılarda yalnızca ad değişebilir: değerler olduğu gibi kalır.
    public func edit(of original: [String: String]) -> ConnectionEdit {
        guard let type = original["type"], let originalProfile = ConnectionProfile.matching(type: type, values: original),
              !profile.usesSetupFlow, !originalProfile.usesSetupFlow, profile.kind == originalProfile.kind else {
            return ConnectionEdit(values: original)
        }
        var values = original
        for key in originalProfile.fixed.keys where profile.fixed[key] == nil { values[key] = nil }
        values.merge(profile.fixed) { $1 }
        var secrets: [String: String] = [:]
        for field in profile.fields where !isHidden(field) {
            let text = value(field)
            let parameter = profile.parameter(for: field)
            if field.isSecret {
                if !text.isEmpty {
                    secrets[parameter] = text
                    values[parameter] = nil
                }
            } else {
                values[parameter] = text.isEmpty ? nil : text
            }
        }
        if profile.fields.contains(.vendor) { values["vendor"] = values["vendor"] ?? "other" }
        if kind == .s3, values["access_key_id"] != nil { values["env_auth"] = "false" }
        if let davPath = profile.davPath {
            values["host"] = nil
            values["url"] = Self.davURL(server: value(.host), user: value(.user), path: davPath)?.absoluteString
        }
        let wasAnonymous = originalProfile.allowsAnonymous && original["user"] == Self.anonymousUser
        if isAnonymous, profile.allowsAnonymous {
            values["user"] = Self.anonymousUser
            if !wasAnonymous {
                values["pass"] = nil
                secrets["pass"] = Self.anonymousUser
            }
        } else if wasAnonymous, secrets["pass"] == nil {
            // Saklı parola anonim oturumundur; artık adı olan kullanıcıya ait değildir.
            values["pass"] = nil
        }
        return ConnectionEdit(values: values, secrets: secrets)
    }

    /// Arka ucun varsayılan profiliyle.
    public init(name: String = "", kind: ConnectionKind, values: [ConnectionField: String] = [:]) {
        self.init(name: name, profile: .standard(kind), values: values)
    }

    public enum Problem: Equatable, Sendable {
        case invalidName
        case nameInUse
        case missing(ConnectionField)
        case invalidPort
        case invalidURL
    }

    /// rclone bağlantı adları: harf, rakam, "_", "-", ".", "+", "@" ve boşluk; boşluk ya da "-" ile başlamaz, boşlukla bitmez.
    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, name.first != " ", name.first != "-", name.last != " " else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || "_-.+@ ".unicodeScalars.contains(scalar)
        }
    }

    private func value(_ field: ConnectionField) -> String {
        (values[field] ?? "").trimmingCharacters(in: field.isSecret ? [] : .whitespaces)
    }

    /// - Parameter original: Düzenlenen bağlantının bölümü; orada değeri olan gizli alan boş bırakılabilir (değişmez).
    public func problems(existingNames: Set<String>, keeping original: [String: String]? = nil) -> [Problem] {
        var problems: [Problem] = []
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !Self.isValidName(trimmed) { problems.append(.invalidName) }
        if existingNames.contains(trimmed) { problems.append(.nameInUse) }
        for field in profile.fields where profile.required.contains(field) && !isHidden(field) {
            if field.isSecret, original?[profile.parameter(for: field)]?.isEmpty == false { continue }
            if value(field).trimmingCharacters(in: .whitespaces).isEmpty { problems.append(.missing(field)) }
        }
        if profile.fields.contains(.port), let port = values[.port], !port.isEmpty {
            if Int(port).map({ !(1...65535).contains($0) }) ?? true { problems.append(.invalidPort) }
        }
        if profile.fields.contains(.url), let text = values[.url], !text.isEmpty {
            let scheme = URL(string: text)?.scheme?.lowercased()
            if scheme != "http" && scheme != "https" || URL(string: text)?.host?.isEmpty != false { problems.append(.invalidURL) }
        }
        // rclone uç noktaları şemasız da yazılır ("s3.wasabisys.com"); şema yoksa https sayılır.
        if profile.fields.contains(.endpoint), !value(.endpoint).isEmpty, Self.webURL(value(.endpoint)) == nil {
            problems.append(.invalidURL)
        }
        if let davPath = profile.davPath, !value(.host).isEmpty, !value(.user).isEmpty,
           Self.davURL(server: value(.host), user: value(.user), path: davPath) == nil {
            problems.append(.invalidURL)
        }
        return problems
    }

    /// rclone `config/create` parametreleri: profilin sabit değerleri ve dolu alanlar (boş değerler gönderilmez).
    public var parameters: [String: String] {
        var parameters = profile.fixed
        for field in profile.fields where !value(field).isEmpty && !isHidden(field) {
            parameters[profile.parameter(for: field)] = value(field)
        }
        if isAnonymous, profile.allowsAnonymous {
            parameters["user"] = Self.anonymousUser
            parameters["pass"] = Self.anonymousUser
        }
        if profile.fields.contains(.vendor) { parameters["vendor"] = parameters["vendor"] ?? "other" }
        if kind == .s3, parameters["access_key_id"] != nil { parameters["env_auth"] = "false" }
        if let davPath = profile.davPath {
            parameters["host"] = nil
            parameters["url"] = Self.davURL(server: value(.host), user: value(.user), path: davPath)?.absoluteString
        }
        return parameters
    }

    /// Tarayıcıda oturum açılan profillerde Descarcator'ın kaydı rclone'a verilir; kullanıcı kendi istemci kimliğini
    /// girdiyse ya da hizmetin kaydı henüz yoksa (rclone'un paylaşılan istemcisi) değerler olduğu gibi kalır.
    public func parameters(using registrations: OAuthRegistrations) -> [String: String] {
        var parameters = self.parameters
        guard profile.usesBrowserSignIn, (parameters["client_id"] ?? "").isEmpty else { return parameters }
        parameters["client_secret"] = nil
        parameters.merge(registrations.parameters(forBackend: kind.backend)) { $1 }
        return parameters
    }

    /// Bu taslak Descarcator'ın kendi OAuth kaydıyla oturum açar.
    public func usesDescarcatorClient(_ registrations: OAuthRegistrations) -> Bool {
        profile.usesBrowserSignIn && value(.clientID).isEmpty && registrations.client(forBackend: kind.backend) != nil
    }

    /// http(s) adresi; şema yazılmadıysa https.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Nextcloud / ownCloud WebDAV adresi: "cloud.example.com" ya da "https://example.com/nextcloud" + kullanıcının
    /// dosya yolu. Adres zaten "/remote.php/" içeriyorsa olduğu gibi kullanılır.
    public static func davURL(server: String, user: String, path template: String) -> URL? {
        let server = server.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, let base = webURL(server), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var path = components.path
        if !path.contains("/remote.php/") {
            while path.hasSuffix("/") { path.removeLast() }
            path += String(format: template, user)
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

/// rclone'un bir S3 sağlayıcısı için önerdiği uç noktalar ve bölgeler, sağlayıcıda geçerli seçenekler ve yeni yüklemeler
/// için varsayılanların önerileri (`config/providers`; rclone'un her seçenekte ve örnekte verdiği `Provider` listesi).
public struct S3ProviderHints: Equatable, Sendable {
    public var endpoints: [RcloneConfigStep.Choice]
    public var regions: [RcloneConfigStep.Choice]
    /// Bu sağlayıcıda geçerli seçenekler (ör. `server_side_encryption` yalnızca AWS, Ceph, ChinaMobile ve Minio'da).
    public var options: Set<String>
    /// Yeni yüklemeler için varsayılanların önerileri (`storage_class`, `acl`…).
    public var suggestions: [String: [RcloneConfigStep.Choice]]

    public init(endpoints: [RcloneConfigStep.Choice] = [], regions: [RcloneConfigStep.Choice] = [], options: Set<String> = [],
                suggestions: [String: [RcloneConfigStep.Choice]] = [:]) {
        self.endpoints = endpoints
        self.regions = regions
        self.options = options
        self.suggestions = suggestions
    }

    /// Öneri gösterilen yükleme varsayılanları.
    static let uploadDefaultOptions: Set<String> = Set(ConnectionProfile.s3UploadDefaults.map(\.parameter))

    /// `config/providers` yanıtından sağlayıcı başına öneriler (boş değerler ve "other-v2-signature" atlanır).
    static func parse(_ result: JSONValue) -> [String: S3ProviderHints] {
        guard let s3 = result["providers"]?.array?.first(where: { $0["Name"]?.string == "s3" }) else { return [:] }
        let options = s3["Options"]?.array ?? []
        func providers(_ text: String?) -> [String] {
            (text ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        // Tüm sağlayıcılar `provider` seçeneğinin örnekleridir; `Provider` listesi boş seçenek hepsinde geçerlidir.
        let all = (options.first { $0["Name"]?.string == "provider" }?["Examples"]?.array ?? []).compactMap { $0["Value"]?.string }
        var hints: [String: S3ProviderHints] = [:]
        for option in options {
            guard let name = option["Name"]?.string else { continue }
            let applies = providers(option["Provider"]?.string)
            for provider in applies.isEmpty ? all : applies { hints[provider, default: S3ProviderHints()].options.insert(name) }
            guard name == "endpoint" || name == "region" || uploadDefaultOptions.contains(name) else { continue }
            for example in option["Examples"]?.array ?? [] {
                guard let value = example["Value"]?.string, !value.isEmpty, value != "other-v2-signature" else { continue }
                let lines = (example["Help"]?.string ?? "").split(separator: "\n").map(String.init)
                // Yükleme varsayılanlarında ilk satır çoğu zaman aynıdır ("Owner gets FULL_CONTROL."): tamamı gösterilir.
                let help = (name == "endpoint" || name == "region" ? Array(lines.prefix(1)) : lines).joined(separator: " ")
                let choice = RcloneConfigStep.Choice(value: value, help: help.isEmpty ? value : help)
                let exampleProviders = providers(example["Provider"]?.string)
                for key in exampleProviders.isEmpty ? (applies.isEmpty ? all : applies) : exampleProviders {
                    var entry = hints[key] ?? S3ProviderHints()
                    switch name {
                    case "endpoint": if !entry.endpoints.contains(choice) { entry.endpoints.append(choice) }
                    case "region": if !entry.regions.contains(choice) { entry.regions.append(choice) }
                    default: if !(entry.suggestions[name] ?? []).contains(choice) { entry.suggestions[name, default: []].append(choice) }
                    }
                    hints[key] = entry
                }
            }
        }
        return hints
    }

    /// Google Cloud Storage'ın yükleme varsayılanları için öneriler (`location`, `storage_class`, `object_acl`,
    /// `bucket_acl`; seçenek adına göre).
    static func parseGCS(_ result: JSONValue) -> [String: [RcloneConfigStep.Choice]] {
        guard let gcs = result["providers"]?.array?.first(where: { $0["Name"]?.string == ConnectionKind.gcs.backend }) else { return [:] }
        let names = Set(ConnectionProfile.gcsUploadDefaults.map { ConnectionProfile.googleCloudStorage.parameter(for: $0) })
        var suggestions: [String: [RcloneConfigStep.Choice]] = [:]
        for option in gcs["Options"]?.array ?? [] {
            guard let name = option["Name"]?.string, names.contains(name) else { continue }
            suggestions[name] = (option["Examples"]?.array ?? []).compactMap { example in
                guard let value = example["Value"]?.string, !value.isEmpty else { return nil }
                let help = (example["Help"]?.string ?? "").split(separator: "\n").joined(separator: " ")
                return RcloneConfigStep.Choice(value: value, help: help.isEmpty ? value : help)
            }
        }
        return suggestions
    }
}
