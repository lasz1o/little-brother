import LBAppCore
import LBDomain
import SwiftUI
import UIKit

/// Vorschau und freiwilliges Teilen eines stark gekürzten technischen Scan-Berichts.
/// Es wird kein Freitext erhoben; die App sendet nichts selbstständig.
struct GlassesReportView: View {
    let summary: GlassesScanSummary
    let catalogVersion: String

    @State private var seenAnswer: GlassesSeenAnswer = .unsure
    @State private var selectedModel: KnownGlassesModel = .otherUnknown
    @State private var didCopy = false
    @State private var isShowingMailUnavailableAlert = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    private var reportLanguage: GlassesReportLanguage {
        locale.language.languageCode?.identifier == "en" ? .english : .german
    }

    private var report: GlassesReport {
        GlassesReport.make(
            from: summary,
            seen: seenAnswer,
            reportedModel: seenAnswer == .yes ? selectedModel : nil,
            appVersion: GlassesDeviceMetadata.shortAppVersion,
            catalogVersion: catalogVersion,
            deviceModel: GlassesDeviceMetadata.hardwareIdentifier,
            iosVersion: GlassesDeviceMetadata.iosMajorMinor
        )
    }

    private var markdownText: String {
        GlassesReportFormatter.markdown(for: report, language: reportLanguage)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Hast du eine Kamerabrille gesehen?", selection: $seenAnswer) {
                        ForEach(GlassesSeenAnswer.allCases, id: \.self) { answer in
                            Text(GlassesPresentation.label(for: answer)).tag(answer)
                        }
                    }
                    .adaptivePickerStyle()
                    .accessibilityIdentifier("glassesReport.seen")

                    if seenAnswer == .yes {
                        Picker("Welches Modell? (optional)", selection: $selectedModel) {
                            ForEach(KnownGlassesModel.allCases, id: \.self) { model in
                                Text(GlassesPresentation.label(for: model)).tag(model)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("glassesReport.model")
                    }
                } header: {
                    Text("Deine Beobachtung")
                } footer: {
                    Text("Es gibt bewusst kein Freitextfeld. So bleiben persönliche Angaben ausgeschlossen.")
                        .foregroundStyle(LBColor.secondaryText)
                }

                Section {
                    GlassesReportPreviewTextView(text: markdownText)
                        .accessibilityIdentifier("glassesReport.preview")
                } header: {
                    Text("Vollständiger Bericht")
                } footer: {
                    Text("Enthält keinen Ort, keine Uhrzeit, keine Geräteadresse und keine Klartext-Namen. Nutzdaten sind auf die ersten 8 Bytes gekürzt.")
                        .foregroundStyle(LBColor.secondaryText)
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label {
                            Text("Das GitHub-Issue ist öffentlich und unter deinem GitHub-Konto sichtbar; der Bericht selbst enthält keine Angaben über dich.")
                                .font(.subheadline)
                                .foregroundStyle(LBColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            AttributeIcon(systemName: "globe")
                        }
                        .accessibilityElement(children: .combine)

                        VStack(spacing: 8) {
                            if let issueURL = GlassesReportFormatter.githubIssueURL(for: report, language: reportLanguage) {
                                Button {
                                    openURL(issueURL)
                                } label: {
                                    Label("Auf GitHub melden", systemImage: "arrow.up.right.square")
                                        .foregroundStyle(LBColor.onAccent)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.large)
                                .accessibilityIdentifier("glassesReport.github")
                            }

                            if let mailURL = GlassesReportFormatter.mailtoURL(for: report, language: reportLanguage) {
                                Button {
                                    openURL(mailURL) { accepted in
                                        if !accepted {
                                            isShowingMailUnavailableAlert = true
                                        }
                                    }
                                } label: {
                                    Label("Per Mail senden", systemImage: "envelope")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glass)
                                .controlSize(.large)
                                .accessibilityIdentifier("glassesReport.mail")
                            }

                            Button {
                                UIPasteboard.general.string = markdownText
                                didCopy = true
                            } label: {
                                Label(didCopy ? "Bericht kopiert" : "Bericht kopieren", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .accessibilityIdentifier("glassesReport.copy")

                            ShareLink(item: markdownText) {
                                Label("Teilen …", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .accessibilityIdentifier("glassesReport.share")
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Bericht selbst teilen")
                }
            }
            .navigationTitle("Technischer Bericht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                        .accessibilityIdentifier("glassesReport.cancel")
                }
            }
            .alert("Keine Mail-App verfügbar", isPresented: $isShowingMailUnavailableAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Auf diesem Gerät ist kein E-Mail-Konto eingerichtet. Du kannst den Bericht stattdessen kopieren oder als GitHub-Issue öffnen.")
            }
        }
    }
}

private struct GlassesReportPreviewTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        style.lineBreakMode = .byWordWrapping
        let baseFontSize = UIFont.preferredFont(
            forTextStyle: .footnote,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        let font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .monospacedSystemFont(ofSize: baseFontSize, weight: .regular))
        view.attributedText = NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: style, .foregroundColor: UIColor.label]
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: ceil(height))
    }
}
