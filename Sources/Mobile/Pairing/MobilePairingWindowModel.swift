import CMUXMobileCore
import Foundation
import Observation

/// State behind the pairing window: the one-time offer the QR code shows, its
/// countdown, and what happens when a phone pairs or the code runs out.
@MainActor
@Observable
final class MobilePairingWindowModel {
    enum Phase: Equatable {
        case showing(offer: CmxLocalPairingOffer, expiresAt: Date)
        case expired
        case paired(deviceName: String)
        case unavailable(MobilePairingUnavailableReason)
    }

    private(set) var phase: Phase = .unavailable(.starting)
    private(set) var now = Date()

    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var devicesObserver: NSObjectProtocol?
    @ObservationIgnored private var deviceIDsBeforeOffer: Set<String> = []

    /// Shows a fresh code and starts watching for the pairing to complete.
    func start() {
        refresh()
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
        if devicesObserver == nil {
            devicesObserver = NotificationCenter.default.addObserver(
                forName: .mobilePairedDevicesDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.devicesChanged() }
            }
        }
    }

    /// Issues a new code (New Code / Try Again) once the listener is ready.
    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            _ = await MobileHostService.shared.ensureListeningAndReady()
            guard !Task.isCancelled else { return }
            self?.showCurrentOffer()
        }
    }

    private func showCurrentOffer() {
        let service = MobileHostService.shared
        if let reason = service.pairingUnavailableReason() {
            phase = .unavailable(reason)
            return
        }
        guard let made = service.makePairingOffer() else {
            phase = .unavailable(.starting)
            return
        }
        deviceIDsBeforeOffer = Set(service.pairedDevices.map(\.id))
        now = Date()
        phase = .showing(offer: made.offer, expiresAt: made.expiresAt)
    }

    /// The window closed: the code must not outlive it.
    func stop() {
        tickTask?.cancel()
        tickTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        if let devicesObserver {
            NotificationCenter.default.removeObserver(devicesObserver)
        }
        devicesObserver = nil
        MobileHostService.shared.withdrawPairingOffer()
    }

    var secondsRemaining: Int {
        guard case let .showing(_, expiresAt) = phase else { return 0 }
        return max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    private func tick() {
        now = Date()
        if case let .showing(_, expiresAt) = phase, now >= expiresAt {
            phase = .expired
            MobileHostService.shared.withdrawPairingOffer()
        }
    }

    private func devicesChanged() {
        guard case .showing = phase else { return }
        if let paired = MobileHostService.shared.pairedDevices.first(where: { !deviceIDsBeforeOffer.contains($0.id) }) {
            phase = .paired(deviceName: paired.name)
        }
    }
}
