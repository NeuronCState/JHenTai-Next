import SwiftUI

/// Native Liquid Glass overlay presenting `ui.toast` and `ui.snack` events emitted by Dart.
@available(iOS 26.0, macOS 26.0, *)
public struct ToastSnackOverlayView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Environment(\.duoLayoutMetrics) private var duo

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        // The clear background fills the shell overlay without becoming a hit target.
        // Snack and toast controls are overlaid on top of it, so taps outside them pass through.
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let snack = client.activeSnack {
                        snackBanner(snack)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let toast = client.activeToast {
                        toastPill(toast)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.top, 10)
                .padding(.horizontal, 16)
            }
            .animation(.spring(duration: 0.28), value: client.activeToast?.id)
            .animation(.spring(duration: 0.30), value: client.activeSnack?.id)
    }

    private func toastPill(_ toast: ToastEvent) -> some View {
        Text(toast.message)
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .truncationMode(.tail)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: 440)
            .jhGlassCard(cornerRadius: 16, interactive: true)
            .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture {
                client.dismissToast()
            }
    }

    private func snackBanner(_ snack: SnackEvent) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if !snack.title.isEmpty {
                    Text(snack.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                if !snack.message.isEmpty {
                    Text(snack.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if snack.hasAction, let actionId = snack.actionId {
                Button(client.t("open")) {
                    Task { await runSnackAction(actionId) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                client.dismissSnack()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .jhTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(client.t("close"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 460)
        .jhGlassCard(cornerRadius: 18, interactive: true)
        .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
    }

    private func runSnackAction(_ actionId: String) async {
        do {
            let invoked = try await client.invokeSnackAction(actionId: actionId)
            guard invoked else {
                client.showLocalToast(client.t("unableToLoad"))
                return
            }
            client.dismissSnack()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}
