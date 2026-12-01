import Foundation

/// Mobile integration settings for pairing and syncing with cmux on iOS.
public struct MobileCatalogSection: SettingCatalogSection {
    /// Mac-side iOS pairing host. Release defaults OFF so macOS never asks for
    /// Local Network permission until the user opts in from Settings. DEBUG
    /// (dev) builds default ON so a dev Mac advertises its attach route without a
    /// manual Settings toggle — this is what lets a fresh dev iOS build discover
    /// the Mac automatically (see MacPairedMacBackupPublisher). An explicit user
    /// toggle still wins on either build.
    public let iOSPairingHost = DefaultsKey<Bool>(
        id: "mobile.iOSPairingHost.enabled",
        defaultValue: Self.iOSPairingHostDefault,
        userDefaultsKey: "mobile.iOSPairingHost.enabled"
    )

    #if DEBUG
    private static let iOSPairingHostDefault = true
    #else
    private static let iOSPairingHostDefault = false
    #endif

    /// TCP port the Mac-side iOS pairing listener prefers to bind.
    ///
    /// This is a *preference*: if the port is already in use the listener
    /// falls back to an OS-assigned ephemeral port, and the iOS app is always
    /// handed the actual bound port (so pairing still works). Configure a fixed
    /// port when you need predictable firewall rules or to avoid a conflict.
    /// The default mirrors `CmxMobileDefaults.defaultHostPort`, the protocol
    /// default mobile clients dial when a pairing payload omits a port.
    public let iOSPairingPort = DefaultsKey<Int>(
        id: "mobile.iOSPairingHost.port",
        defaultValue: 58_465,
        userDefaultsKey: "mobile.iOSPairingHost.port"
    )

    /// Optional override for the name the iOS app shows for this Mac during
    /// pairing. Empty means use the Mac's name from System Settings
    /// (`Host.current().localizedName`). Useful when pairing against several
    /// Macs that would otherwise share a name.
    public let iOSPairingDisplayName = DefaultsKey<String>(
        id: "mobile.iOSPairingHost.displayName",
        defaultValue: "",
        userDefaultsKey: "mobile.iOSPairingHost.displayName"
    )

    /// When notifications are sent to paired iPhones. Defaults to only while
    /// the user is away from this Mac, so a phone doesn't buzz for what the
    /// user is already looking at.
    public let phoneNotifications = DefaultsKey<PhoneNotificationForwarding>(
        id: "mobile.phoneNotifications",
        defaultValue: .whenAway,
        userDefaultsKey: "mobile.phoneNotifications"
    )

    /// Base URL of an OpenAI-compatible speech-to-text server that transcribes
    /// paired iPhones' dictation, e.g. `http://127.0.0.1:9477/v1`. The phone
    /// sends its clip to this Mac, which posts it to `<url>/audio/transcriptions`,
    /// so a server listening only on this Mac's loopback works. Empty turns
    /// dictation through the Mac off.
    public let dictationServerURL = DefaultsKey<String>(
        id: "mobile.dictation.serverURL",
        defaultValue: "",
        userDefaultsKey: "mobile.dictation.serverURL"
    )

    /// The model named in each transcription request.
    public let dictationModel = DefaultsKey<String>(
        id: "mobile.dictation.model",
        defaultValue: "whisper-1",
        userDefaultsKey: "mobile.dictation.model"
    )

    /// Creates the Mobile settings catalog section.
    public init() {}
}
