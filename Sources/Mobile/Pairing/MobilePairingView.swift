import AppKit
import CMUXMobileCore
import CmuxFoundation
import SwiftUI

/// The pairing window: a one-time QR code for cmux on the iPhone, the same
/// details for manual entry, and the code's countdown.
struct MobilePairingView: View {
    let model: MobilePairingWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "mobile.pairing.heading", defaultValue: "Scan with cmux on your iPhone"))
                    .cmuxFont(size: 20, weight: .semibold)
                Text(String(
                    localized: "mobile.pairing.instructions",
                    defaultValue: "Open cmux on your iPhone, tap Pair, and scan this code. The iPhone needs Tailscale running, signed in to the same tailnet as this Mac."
                ))
                .cmuxFont(size: 13)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(24)
        // The window takes this view's size (no empty space below the content).
        .frame(width: 440, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case let .showing(offer, _):
            MobilePairingQRImageView(payload: offer.urlString)
                .frame(width: 240, height: 240)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("MobilePairingQRCode")
            manualEntry(offer)
            let remaining = Self.countdown(model.secondsRemaining)
            Text(String(
                localized: "mobile.pairing.expiresIn",
                defaultValue: "This code works once and expires in \(remaining)."
            ))
            .cmuxFont(size: 12)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        case .expired:
            message(
                String(localized: "mobile.pairing.expired", defaultValue: "This code expired."),
                systemImage: "clock.badge.exclamationmark",
                action: String(localized: "mobile.pairing.newCode", defaultValue: "New Code")
            )
        case let .paired(deviceName):
            message(
                String(localized: "mobile.pairing.paired", defaultValue: "Paired with \(deviceName)."),
                systemImage: "checkmark.circle.fill",
                action: nil
            )
        case let .unavailable(reason):
            message(
                Self.text(for: reason),
                systemImage: "exclamationmark.triangle.fill",
                action: String(localized: "mobile.pairing.tryAgain", defaultValue: "Try Again")
            )
        }
    }

    private func manualEntry(_ offer: CmxLocalPairingOffer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "mobile.pairing.manual.heading", defaultValue: "Or enter these on the iPhone"))
                .cmuxFont(size: 12, weight: .medium)
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text(String(localized: "mobile.pairing.manual.address", defaultValue: "Address"))
                        .foregroundStyle(.secondary)
                    // Verbatim: as localized text the port would be grouped ("58,465").
                    Text(verbatim: "\(offer.host):\(offer.port)")
                        .textSelection(.enabled)
                        .accessibilityIdentifier("MobilePairingAddress")
                }
                GridRow {
                    Text(String(localized: "mobile.pairing.manual.code", defaultValue: "Code"))
                        .foregroundStyle(.secondary)
                    Text(CmxLocalPairingCode.grouped(offer.code))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("MobilePairingCode")
                }
            }
            .cmuxFont(size: 13, design: .monospaced)
            Button(String(localized: "mobile.pairing.copyCode", defaultValue: "Copy Code")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(offer.code, forType: .string)
            }
            .controlSize(.small)
        }
    }

    private func message(_ text: String, systemImage: String, action: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(text, systemImage: systemImage)
                .cmuxFont(size: 14)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("MobilePairingMessage")
            if let action {
                Button(action) { model.refresh() }
                    .accessibilityIdentifier("MobilePairingRetry")
            }
        }
    }

    static func text(for reason: MobilePairingUnavailableReason) -> String {
        switch reason {
        case .pairingDisabled:
            return String(localized: "mobile.pairing.unavailable.disabled", defaultValue: "Turn on iOS Pairing in Settings > Mobile first.")
        case .tailscaleNotRunning:
            return String(localized: "mobile.pairing.unavailable.tailscale", defaultValue: "Tailscale is not running on this Mac. Start Tailscale, then try again.")
        case let .pairingDataUnreadable(detail):
            return String(localized: "mobile.pairing.unavailable.data", defaultValue: "The Mac's pairing data could not be read: \(detail)")
        case .starting:
            return String(localized: "mobile.pairing.unavailable.starting", defaultValue: "The pairing listener is still starting.")
        }
    }

    static func countdown(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
