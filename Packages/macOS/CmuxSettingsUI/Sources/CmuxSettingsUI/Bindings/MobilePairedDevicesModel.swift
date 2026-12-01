import Foundation
import Observation

/// `@Observable` view-model for the Mobile section's paired-device list.
///
/// Like ``MobilePairingStatusModel``: construction touches nothing;
/// ``startObserving()`` seeds ``devices`` from
/// ``SettingsHostActions/mobilePairedDevices()`` and follows
/// ``SettingsHostActions/mobilePairedDeviceUpdates()`` until the model is
/// released.
@MainActor
@Observable
final class MobilePairedDevicesModel {
    private(set) var devices: [MobilePairedDeviceSnapshot] = []

    @ObservationIgnored private let currentDevices: () -> [MobilePairedDeviceSnapshot]
    @ObservationIgnored private let makeStream: () -> AsyncStream<[MobilePairedDeviceSnapshot]>
    @ObservationIgnored private let driver = SettingReadDriver<[MobilePairedDeviceSnapshot]>()
    @ObservationIgnored private var hasStarted = false

    convenience init(hostActions: SettingsHostActions) {
        self.init(
            currentDevices: { hostActions.mobilePairedDevices() },
            makeStream: { hostActions.mobilePairedDeviceUpdates() }
        )
    }

    init(
        currentDevices: @escaping () -> [MobilePairedDeviceSnapshot],
        makeStream: @escaping () -> AsyncStream<[MobilePairedDeviceSnapshot]>
    ) {
        self.currentDevices = currentDevices
        self.makeStream = makeStream
    }

    /// Idempotent: the first call reads the list and starts observation.
    func startObserving() {
        guard !hasStarted else { return }
        hasStarted = true
        devices = currentDevices()
        driver.activate(makeStream) { [weak self] devices in
            self?.devices = devices
        }
    }
}

