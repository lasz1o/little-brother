import LBAppCore
import LBDomain
import SwiftUI

/// Ortssuche für Karte und Umgebung. Eingaben gehen an Apple; die App speichert keine Suchhistorie.
struct PlaceSearchSheet: View {
    let title: LocalizedStringKey
    let onSelect: (ManualPlace) -> Void
    @State private var model: PlaceSearchModel
    @FocusState private var isSearchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(searcher: any PlaceSearching, title: LocalizedStringKey, onSelect: @escaping (ManualPlace) -> Void) {
        self.title = title
        self.onSelect = onSelect
        _model = State(initialValue: PlaceSearchModel(searcher: searcher))
    }

    var body: some View {
        NavigationStack {
            List {
                if let suggestions = model.suggestions.value {
                    ForEach(suggestions) { suggestion in
                        Button {
                            Task { await choose(suggestion) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.title)
                                    .foregroundStyle(.primary)
                                if !suggestion.subtitle.isEmpty {
                                    Text(suggestion.subtitle)
                                        .font(.subheadline)
                                        .foregroundStyle(LBColor.secondaryText)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: LBMetrics.minimumTapTarget, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isResolving)
                    }
                }
            }
            .overlay { stateOverlay }
            .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Ort oder Adresse")
            .searchFocused($isSearchFocused)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
            .onAppear { isSearchFocused = true }
        }
    }

    @ViewBuilder private var stateOverlay: some View {
        if model.isResolving {
            ProgressView()
        } else if model.resolveFailed {
            ContentUnavailableView(
                "Ort nicht gefunden",
                systemImage: "mappin.slash",
                description: Text("Dieser Ort konnte nicht aufgelöst werden. Versuche einen anderen Vorschlag.").foregroundStyle(LBColor.secondaryText)
            )
        } else {
            switch model.suggestions {
            case .idle:
                ContentUnavailableView {
                    Label("Ort suchen", systemImage: "magnifyingglass")
                } description: {
                    Text("Die Suche nutzt Apple Maps. Deine Eingaben gehen an Apple; LittleBrother speichert keine Suchhistorie.")
                        .foregroundStyle(LBColor.secondaryText)
                }
            case .empty:
                ContentUnavailableView.search(text: model.query)
            case .failed(let message, _):
                ContentUnavailableView("Suche nicht verfügbar", systemImage: "wifi.slash", description: Text(message).foregroundStyle(LBColor.secondaryText))
            case .loading(previous: nil):
                ProgressView()
            case .loading, .loaded:
                EmptyView()
            }
        }
    }

    private func choose(_ suggestion: PlaceSuggestion) async {
        guard let place = await model.select(suggestion) else { return }
        onSelect(place)
        dismiss()
    }
}

#Preview {
    PlaceSearchSheet(searcher: StaticPlaceSearch.preview, title: "Ort suchen") { _ in }
}
