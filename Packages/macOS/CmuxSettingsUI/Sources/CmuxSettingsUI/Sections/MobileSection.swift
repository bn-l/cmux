import CmuxFoundation
import CmuxSettings
import SwiftUI

/// **Mobile** section — Mac-side controls for pairing and syncing with
/// cmux on iOS: the pairing-host toggle, the preferred listener port (with a
/// live bound-port indicator), an optional display-name override, and
/// connection/route diagnostics.
@MainActor
public struct MobileSection: View {
    @State private var iOSPairingHost: DefaultsValueModel<Bool>
    @State private var port: DefaultsValueModel<Int>
    @State private var displayName: DefaultsValueModel<String>
    @State private var phoneNotifications: DefaultsValueModel<PhoneNotificationForwarding>
    @State private var dictationServerURL: DefaultsValueModel<String>
    @State private var dictationModel: DefaultsValueModel<String>
    /// The server's model ids from the last Test, for the model picker.
    @State private var dictationModels: [String] = []
    /// The last Test's outcome, shown under the model row.
    @State private var dictationTestResult: MobileDictationModelsResult?
    @State private var isTestingDictation = false
    @State private var status: MobilePairingStatusModel
    @State private var pairedDevices: MobilePairedDevicesModel
    /// The device whose Remove button was clicked, pending confirmation.
    @State private var deviceToRemove: MobilePairedDeviceSnapshot?

    /// The user's in-progress port edit, or `nil` when the field should track
    /// the persisted value. Local so editing does not rebind the listener; only
    /// the **Apply** button does, after checking the port is free. `nil` lets the
    /// field reflect `port.current` once `DefaultsValueModel` has loaded the
    /// saved value (it seeds the catalog default first, then yields the real one).
    @State private var editedPort: Int?
    /// Result of the most recent Apply, shown inline. Cleared when the edit changes.
    @State private var applyResult: MobilePairingPortApplyResult?
    /// Guards against overlapping Apply taps while a probe is in flight.
    @State private var isApplying = false

    /// Host bridge: opens the pairing window, applies the port (availability
    /// checked), and supplies the live pairing status and default display name.
    private let hostActions: SettingsHostActions

    private static let columnWidth: CGFloat = 196

    /// Creates a Mobile settings section bound to the supplied settings stores.
    ///
    /// - Parameters:
    ///   - defaultsStore: UserDefaults-backed store for the pairing settings.
    ///   - catalog: The settings catalog defining the mobile keys.
    ///   - hostActions: Host bridge for the pairing window, port apply, and the
    ///     live pairing status the package can't produce itself.
    public init(
        defaultsStore: UserDefaultsSettingsStore,
        catalog: SettingCatalog,
        hostActions: SettingsHostActions
    ) {
        _iOSPairingHost = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.iOSPairingHost))
        _port = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.iOSPairingPort))
        _displayName = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.iOSPairingDisplayName))
        _phoneNotifications = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.phoneNotifications))
        _dictationServerURL = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.dictationServerURL))
        _dictationModel = State(initialValue: DefaultsValueModel(store: defaultsStore, key: catalog.mobile.dictationModel))
        _status = State(initialValue: MobilePairingStatusModel(hostActions: hostActions))
        _pairedDevices = State(initialValue: MobilePairedDevicesModel(hostActions: hostActions))
        self.hostActions = hostActions
    }

    /// The value shown in the field: the user's edit if any, otherwise the
    /// persisted port (which updates once it loads).
    private var draftPort: Int {
        editedPort ?? port.current
    }

    /// The port currently in effect: the bound port when running, otherwise the
    /// persisted preference. Apply is offered only when the draft differs from it.
    private var effectivePort: Int {
        status.current?.boundPort ?? port.current
    }

    private var isDraftValid: Bool {
        (1...65535).contains(draftPort)
    }

    /// The Mobile settings section content.
    public var body: some View {
        Group {
            SettingsSectionHeader(String(localized: "settings.section.mobile", defaultValue: "Mobile"), section: .mobile)
            SettingsCard {
                pairDeviceRow
                SettingsCardDivider()
                iOSPairingHostRow
                SettingsCardDivider()
                portRow
                boundPortStatusRow
                SettingsCardDivider()
                displayNameRow
                SettingsCardDivider()
                phoneNotificationsRow
                if iOSPairingHost.current {
                    SettingsCardDivider()
                    diagnostics
                }
                SettingsCardNote(String(
                    localized: "settings.mobile.port.note",
                    defaultValue: "Click Apply to change the port. cmux checks the port is free first: if it's in use, the current listener keeps running untouched; if it's free, it rebinds and connected devices reconnect on the new port."
                ))
            }
            dictationCard
            pairedDevicesCard
        }
        .task { startObservingSettings() }
        .confirmationDialog(
            String(localized: "settings.mobile.pairedDevices.remove.title", defaultValue: "Remove this iPhone?"),
            isPresented: Binding(get: { deviceToRemove != nil }, set: { if !$0 { deviceToRemove = nil } }),
            presenting: deviceToRemove
        ) { device in
            Button(String(localized: "settings.mobile.pairedDevices.remove.confirm", defaultValue: "Remove"), role: .destructive) {
                Task { _ = await hostActions.removeMobilePairedDevice(id: device.id) }
            }
        } message: { device in
            Text(String(
                localized: "settings.mobile.pairedDevices.remove.message",
                defaultValue: "\(device.name) is disconnected now and has to pair again to connect to this Mac."
            ))
        }
    }

    /// The phones paired with this Mac, each with a Remove button.
    @ViewBuilder
    private var pairedDevicesCard: some View {
        SettingsCard {
            if pairedDevices.devices.isEmpty {
                SettingsCardNote(String(
                    localized: "settings.mobile.pairedDevices.empty",
                    defaultValue: "No iPhones are paired with this Mac. Use Pair… to add one."
                ))
            } else {
                ForEach(pairedDevices.devices) { device in
                    pairedDeviceRow(device)
                    if device.id != pairedDevices.devices.last?.id {
                        SettingsCardDivider()
                    }
                }
            }
        }
    }

    private func pairedDeviceRow(_ device: MobilePairedDeviceSnapshot) -> some View {
        SettingsCardRow(
            configurationReview: .action,
            searchAnchorID: nil,
            device.name,
            subtitle: Self.pairedDeviceSubtitle(device)
        ) {
            Button(String(localized: "settings.mobile.pairedDevices.remove", defaultValue: "Remove")) {
                deviceToRemove = device
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("SettingsMobileRemovePairedDevice")
        }
    }

    static func pairedDeviceSubtitle(_ device: MobilePairedDeviceSnapshot) -> String {
        let paired = device.pairedAt.formatted(date: .abbreviated, time: .omitted)
        guard let lastSeen = device.lastSeenAt else {
            return String(
                localized: "settings.mobile.pairedDevices.subtitle.neverConnected",
                defaultValue: "Paired \(paired). Not connected yet."
            )
        }
        let seen = lastSeen.formatted(date: .abbreviated, time: .shortened)
        return String(
            localized: "settings.mobile.pairedDevices.subtitle",
            defaultValue: "Paired \(paired). Last connected \(seen)."
        )
    }

    private func startObservingSettings() {
        let models: [any SettingObservationStarting] = [
            iOSPairingHost,
            port,
            displayName,
            phoneNotifications,
            dictationServerURL,
            dictationModel,
            status,
            pairedDevices,
        ]
        models.forEach { $0.startObserving() }
    }

    @ViewBuilder
    private var pairDeviceRow: some View {
        SettingsCardRow(
            configurationReview: .action,
            searchAnchorID: "setting:mobile:pairDevice",
            String(localized: "settings.mobile.pairDevice", defaultValue: "Pair a Device"),
            subtitle: String(localized: "settings.mobile.pairDevice.subtitle", defaultValue: "Show a one-time QR code to pair an iPhone with this Mac.")
        ) {
            Button(String(localized: "settings.mobile.pairDevice.button", defaultValue: "Pair…")) {
                hostActions.openMobilePairingWindow()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("SettingsMobilePairDeviceButton")
        }
    }

    @ViewBuilder
    private var iOSPairingHostRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:mobile:iOSPairingHost",
            String(localized: "settings.mobile.iOSPairingHost", defaultValue: "iOS Pairing"),
            subtitle: iOSPairingHost.current
                ? String(localized: "settings.mobile.iOSPairingHost.subtitleOn", defaultValue: "Paired iPhones can connect to this Mac over Tailscale. Nothing listens on your local network.")
                : String(localized: "settings.mobile.iOSPairingHost.subtitleOff", defaultValue: "Keeps the Mac-side iOS pairing listener off until you enable it here.")
        ) {
            Toggle("", isOn: Binding(get: { iOSPairingHost.current }, set: { iOSPairingHost.set($0) }))
                .labelsHidden()
                .controlSize(.small)
                .accessibilityIdentifier("SettingsMobileIOSPairingHostToggle")
        }
    }

    @ViewBuilder
    private var portRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:mobile:iOSPairingPort",
            String(localized: "settings.mobile.port", defaultValue: "Pairing Port"),
            subtitle: String(localized: "settings.mobile.port.subtitle", defaultValue: "Preferred TCP port for the iOS pairing listener (1–65535).")
        ) {
            HStack(spacing: 8) {
                TextField(
                    "",
                    value: Binding(get: { draftPort }, set: { editedPort = $0 }),
                    format: .number.grouping(.never)
                )
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
                .onChange(of: editedPort) { applyResult = nil }
                .onSubmit { applyDraftPort() }
                .accessibilityIdentifier("SettingsMobilePairingPortField")

                Button(String(localized: "settings.mobile.port.apply", defaultValue: "Apply")) {
                    applyDraftPort()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isApplying || !isDraftValid || draftPort == effectivePort)
                .accessibilityIdentifier("SettingsMobilePairingPortApplyButton")
            }
        }
    }

    private func applyDraftPort() {
        let requested = draftPort
        guard !isApplying, isDraftValid, requested != effectivePort else { return }
        isApplying = true
        Task {
            let result = await hostActions.applyMobilePairingPort(requested)
            applyResult = result
            // Keep the field on the attempted value (with its warning) when the
            // port is in use; otherwise let it track the persisted value again.
            if case .portInUse = result {} else { editedPort = nil }
            isApplying = false
        }
    }

    /// Status under the port row: an out-of-range hint, the most recent Apply
    /// result for the cases the live indicator can't convey, or the live
    /// bound-port indicator otherwise.
    @ViewBuilder
    private var boundPortStatusRow: some View {
        if !isDraftValid {
            statusCaption {
                Label(
                    String(localized: "settings.mobile.port.status.invalid", defaultValue: "Port must be between 1 and 65535."),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            }
        } else if case let .portInUse(requested) = applyResult, iOSPairingHost.current {
            // Only while pairing is on — toggling off stops the listener, which
            // would make "still listening on …" wrong.
            statusCaption {
                Label(
                    String(
                        localized: "settings.mobile.port.apply.inUse",
                        defaultValue: "Port \(requested) is in use. Still listening on \(status.current?.boundPort ?? requested)."
                    ),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            }
        } else if case let .savedForLater(saved) = applyResult, !iOSPairingHost.current {
            // Only while pairing is off — once it's on, the live indicator shows
            // the actual listening port instead of this saved-for-later note.
            statusCaption {
                Label(
                    String(localized: "settings.mobile.port.apply.saved", defaultValue: "Saved. Will use port \(saved) when iOS Pairing is on."),
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.secondary)
            }
        } else if iOSPairingHost.current, let snapshot = status.current {
            statusCaption { boundPortStatusText(snapshot) }
        }
    }

    @ViewBuilder
    private func statusCaption(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .cmuxFont(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
    }

    @ViewBuilder
    private func boundPortStatusText(_ snapshot: MobilePairingStatusSnapshot) -> some View {
        if !snapshot.isRunning {
            Text(String(localized: "settings.mobile.port.status.starting", defaultValue: "Starting the pairing listener…"))
                .foregroundStyle(.secondary)
        } else if snapshot.usesEphemeralFallback, let bound = snapshot.boundPort {
            Label(
                String(
                    localized: "settings.mobile.port.status.fallback",
                    defaultValue: "Port \(snapshot.configuredPort) is in use. Listening on \(bound) instead."
                ),
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)
        } else if let bound = snapshot.boundPort {
            Label(
                String(localized: "settings.mobile.port.status.ok", defaultValue: "Listening on port \(bound)."),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var phoneNotificationsRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:mobile:phoneNotifications",
            String(localized: "settings.mobile.phoneNotifications", defaultValue: "Notify iPhones"),
            subtitle: String(
                localized: "settings.mobile.phoneNotifications.subtitle",
                defaultValue: "Sends cmux notifications to paired iPhones while their app is connected. \"When away\" means this Mac is locked, its display is asleep, or it has had no input for two minutes."
            ),
            controlWidth: Self.columnWidth
        ) {
            Picker("", selection: Binding(get: { phoneNotifications.current }, set: { phoneNotifications.set($0) })) {
                Text(String(localized: "settings.mobile.phoneNotifications.whenAway", defaultValue: "When away"))
                    .tag(PhoneNotificationForwarding.whenAway)
                Text(String(localized: "settings.mobile.phoneNotifications.always", defaultValue: "Always"))
                    .tag(PhoneNotificationForwarding.always)
                Text(String(localized: "settings.mobile.phoneNotifications.never", defaultValue: "Never"))
                    .tag(PhoneNotificationForwarding.never)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityIdentifier("SettingsMobilePhoneNotificationsPicker")
        }
    }

    /// Dictation from paired iPhones, transcribed by a speech-to-text server
    /// this Mac can reach. The phone sends its recording here; it never
    /// contacts the server itself.
    @ViewBuilder
    private var dictationCard: some View {
        SettingsCard {
            SettingsCardRow(
                configurationReview: .settingsOnly,
                searchAnchorID: "setting:mobile:dictationServerURL",
                String(localized: "settings.mobile.dictation.server", defaultValue: "Dictation Server"),
                subtitle: String(
                    localized: "settings.mobile.dictation.server.subtitle",
                    defaultValue: "An OpenAI-compatible speech-to-text API. Paired iPhones send their dictation to this Mac, which forwards it here. Leave empty to dictate on the iPhone."
                ),
                controlWidth: Self.columnWidth
            ) {
                TextField(
                    "http://127.0.0.1:9477/v1",
                    text: Binding(get: { dictationServerURL.current }, set: {
                        dictationServerURL.set($0)
                        dictationTestResult = nil
                    })
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit { testDictationServer() }
                .accessibilityIdentifier("SettingsMobileDictationServerField")
            }
            SettingsCardDivider()
            SettingsCardRow(
                configurationReview: .settingsOnly,
                searchAnchorID: "setting:mobile:dictationModel",
                String(localized: "settings.mobile.dictation.model", defaultValue: "Dictation Model"),
                subtitle: String(localized: "settings.mobile.dictation.model.subtitle", defaultValue: "Test lists the models the server offers."),
                controlWidth: Self.columnWidth
            ) {
                HStack(spacing: 8) {
                    Picker("", selection: Binding(get: { dictationModel.current }, set: { dictationModel.set($0) })) {
                        ForEach(Self.modelChoices(fetched: dictationModels, current: dictationModel.current), id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("SettingsMobileDictationModelPicker")

                    Button(String(localized: "settings.mobile.dictation.test", defaultValue: "Test")) {
                        testDictationServer()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isTestingDictation || dictationServerURL.current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("SettingsMobileDictationTestButton")
                }
            }
            if let dictationTestResult {
                statusCaption { dictationTestText(dictationTestResult) }
            }
        }
    }

    /// The fetched models, with the saved model kept first if the server
    /// doesn't list it (so the picker never silently changes it).
    static func modelChoices(fetched: [String], current: String) -> [String] {
        if current.isEmpty || fetched.contains(current) { return fetched }
        return [current] + fetched
    }

    private func testDictationServer() {
        let url = dictationServerURL.current
        guard !isTestingDictation, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isTestingDictation = true
        Task {
            let result = await hostActions.mobileDictationModels(serverURL: url)
            if case let .models(models) = result { dictationModels = models }
            dictationTestResult = result
            isTestingDictation = false
        }
    }

    @ViewBuilder
    private func dictationTestText(_ result: MobileDictationModelsResult) -> some View {
        switch result {
        case let .models(models) where models.contains(dictationModel.current):
            Label(
                String(localized: "settings.mobile.dictation.test.ok", defaultValue: "Connected. The server offers \(dictationModel.current)."),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.secondary)
        case .models:
            Label(
                String(localized: "settings.mobile.dictation.test.missingModel", defaultValue: "Connected, but the server doesn't list \(dictationModel.current). Pick one of its models."),
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)
        case let .failed(message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var displayNameRow: some View {
        // Show this Mac's system name as the placeholder so the user sees the
        // actual default that applies when the override is empty.
        let resolvedName = hostActions.mobilePairingDefaultDisplayName()
        let placeholder = resolvedName.isEmpty
            ? String(localized: "settings.mobile.displayName.placeholder", defaultValue: "This Mac's name")
            : resolvedName
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:mobile:iOSPairingDisplayName",
            String(localized: "settings.mobile.displayName", defaultValue: "Display Name"),
            subtitle: String(localized: "settings.mobile.displayName.subtitle", defaultValue: "Name the iOS app shows for this Mac when pairing. Empty uses this Mac's name."),
            controlWidth: Self.columnWidth
        ) {
            TextField(
                placeholder,
                text: Binding(get: { displayName.current }, set: { displayName.set($0) })
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("SettingsMobilePairingDisplayNameField")
        }
    }

    /// Read-only connection count and the reachable routes the phone can use.
    @ViewBuilder
    private var diagnostics: some View {
        let snapshot = status.current
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:mobile:connections",
            String(localized: "settings.mobile.connections", defaultValue: "Connected Devices"),
            subtitle: String(localized: "settings.mobile.connections.subtitle", defaultValue: "iOS devices currently attached to this Mac.")
        ) {
            Text("\(snapshot?.activeConnectionCount ?? 0)")
                .cmuxFont(size: 13, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        routesView(snapshot)
    }

    @ViewBuilder
    private func routesView(_ snapshot: MobilePairingStatusSnapshot?) -> some View {
        if let snapshot, snapshot.isRunning {
            if snapshot.routes.isEmpty {
                SettingsCardNote(String(
                    localized: "settings.mobile.routes.empty",
                    defaultValue: "No reachable addresses yet. Pairing over the network needs Tailscale running on this Mac."
                ))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "settings.mobile.routes.title", defaultValue: "Reachable at"))
                        .cmuxFont(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(snapshot.routes) { route in
                        HStack(spacing: 8) {
                            Text(route.kindLabel)
                                .cmuxFont(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(route.endpoint)
                                .cmuxFont(.caption, design: .monospaced)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
    }
}
