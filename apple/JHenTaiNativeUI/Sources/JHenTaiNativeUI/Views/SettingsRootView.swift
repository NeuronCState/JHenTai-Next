import SwiftUI

/// Native Settings hub routing to every dedicated Phase 4 settings & utility page.
@available(iOS 26.0, macOS 26.0, *)
public struct SettingsRootView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @ObservedObject var navModel: JHenTaiNavigationModel
    public let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?

    public init(
        client: JHenTaiBridgeClient,
        navModel: JHenTaiNavigationModel,
        onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.client = client
        self.navModel = navModel
        self.onRequestSwitchToFlutter = onRequestSwitchToFlutter
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("account")) {
                NavigationLink {
                    AccountSettingsView(client: client)
                } label: {
                    HStack {
                        Label(l10n.t("account"), systemImage: "person.crop.circle")
                        Spacer()
                        Text(l10n.t("accountPool"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(l10n.t("styleAndAppearance")) {
                NavigationLink {
                    StyleSettingsView(
                        client: client,
                        onRequestSwitchToFlutter: onRequestSwitchToFlutter
                    )
                } label: {
                    Label(l10n.t("styleAndAppearance"), systemImage: "paintbrush")
                }
            }

            Section(l10n.t("readingAndContent")) {
                NavigationLink {
                    EHSettingsView(client: client)
                } label: {
                    Label(l10n.t("ehAndTagSets"), systemImage: "globe")
                }

                NavigationLink {
                    ReadSettingsView(client: client)
                } label: {
                    Label(l10n.t("readSettings"), systemImage: "book.pages")
                }

                NavigationLink {
                    PreferenceSettingsView(client: client)
                } label: {
                    Label(l10n.t("preferenceAndBlocking"), systemImage: "slider.horizontal.3")
                }
            }

            Section(l10n.t("connectivityDownloadsAI")) {
                NavigationLink {
                    LanSharingSettingsView(client: client, navModel: navModel)
                } label: {
                    Label(l10n.t("lanHandoffAndSharing"), systemImage: "wifi.circle.fill")
                }

                NavigationLink {
                    NetworkSettingsView(client: client, navModel: navModel)
                } label: {
                    Label(l10n.t("network"), systemImage: "network")
                }

                NavigationLink {
                    DownloadSettingsView(client: client)
                } label: {
                    Label(l10n.t("downloadAndArchiveBot"), systemImage: "arrow.down.circle")
                }

                NavigationLink {
                    InferenceSettingsView(client: client)
                } label: {
                    Label(l10n.t("aiTranslationSuperRes"), systemImage: "sparkles")
                }
            }

            Section(l10n.t("systemAndDiagnostics")) {
                NavigationLink {
                    PerformanceSettingsView(client: client)
                } label: {
                    Label(l10n.t("performance"), systemImage: "gauge.with.dots.needle.67percent")
                }

                NavigationLink {
                    SecuritySettingsView(client: client)
                } label: {
                    Label(l10n.t("securityAndLock"), systemImage: "lock.shield")
                }

                NavigationLink {
                    AdvancedSettingsView(client: client)
                } label: {
                    Label(l10n.t("advancedAndLogs"), systemImage: "wrench.and.screwdriver")
                }

                NavigationLink {
                    AboutSettingsView(client: client)
                } label: {
                    Label(l10n.t("aboutJHenTai"), systemImage: "info.circle")
                }
            }
        }
        .navigationTitle(l10n.t("setting"))
    }
}
