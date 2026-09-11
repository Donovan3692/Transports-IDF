import SwiftUI

// MARK: - GlassSearchBar
// Barre de recherche générique au look Liquid Glass, identique à celle de
// l'onglet Accueil (`StopSearchBar`), réutilisée dans Favoris et Trafic pour
// garder une expérience de recherche cohérente dans toute l'app.

struct GlassSearchBar: View {
    var placeholder: String
    @Binding var text: String
    var autocapitalization: TextInputAutocapitalization = .never
    var isFocused: FocusState<Bool>.Binding? = nil
    var onClear: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            Group {
                if let isFocused {
                    TextField(placeholder, text: $text)
                        .focused(isFocused)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled()
            .submitLabel(.search)

            if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassCard(cornerRadius: 14)
    }
}
