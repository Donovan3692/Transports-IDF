import SwiftUI
import MapKit
import SwiftData

// MARK: - RoutesViewModel

@MainActor
@Observable
final class RoutesViewModel: Identifiable {
    let id = UUID()
    
    // MARK: - State
    var fromQuery = ""
    var toQuery = ""
    
    var fromPlace: Journey.Place?
    var toPlace: Journey.Place?
    
    var fromSuggestions: [Journey.Place] = []
    var toSuggestions: [Journey.Place] = []
    
    var journeys: [Journey] = []
    var selectedJourney: Journey?
    
    var departureDate: Date = .now
    var isArrival = false  // true = "arriver à", false = "partir à"
    
    var isSearchingFrom = false
    var isSearchingTo = false
    var isCalculating = false
    var error: Error?
    
    var showDatePicker = false
    var activeField: Field? = nil
    
    enum Field { case from, to }
    
    // MARK: - Services
    private let idfmService = IDFMService.shared
    private let locationService = LocationService.shared
    private var hasPrepared = false
    
    // MARK: - Search Places

    func prepare() async {
        guard !hasPrepared else { return }
        hasPrepared = true
        await locationService.requestPermissionIfNeeded()
    }
    
    func searchFrom(_ query: String) async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled else { return }
        guard !trimmedQuery.isEmpty else {
            fromSuggestions = []
            isSearchingFrom = false
            return
        }

        isSearchingFrom = true
        let suggestions = (try? await idfmService.places(
            query: trimmedQuery,
            near: locationService.currentCoordinates ?? locationService.safeCoordinates,
            count: 12
        )) ?? []
        guard !Task.isCancelled else { return }
        fromSuggestions = suggestions
        isSearchingFrom = false
    }
    
    func searchTo(_ query: String) async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled else { return }
        guard !trimmedQuery.isEmpty else {
            toSuggestions = []
            isSearchingTo = false
            return
        }

        isSearchingTo = true
        let suggestions = (try? await idfmService.places(
            query: trimmedQuery,
            near: locationService.currentCoordinates ?? locationService.safeCoordinates,
            count: 12
        )) ?? []
        guard !Task.isCancelled else { return }
        toSuggestions = suggestions
        isSearchingTo = false
    }
    
    func selectFrom(_ place: Journey.Place) {
        fromPlace = place
        fromQuery = place.name
        fromSuggestions = []
        activeField = .to
    }
    
    func selectTo(_ place: Journey.Place) {
        toPlace = place
        toQuery = place.name
        toSuggestions = []
        activeField = nil
    }
    
    func useCurrentLocationAsFrom() async {
        let coord = await locationService.refreshCurrentLocation()
        fromQuery = "Ma position"
        fromPlace = Journey.Place(
            name: "Ma position",
            id: "\(coord.lon);\(coord.lat)",
            embeddedType: "address",
            stopArea: nil,
            stopPoint: nil,
            address: nil,
            poi: nil,
            coord: coord
        )
        activeField = .to
    }
    
    func swap() {
        Swift.swap(&fromQuery, &toQuery)
        Swift.swap(&fromPlace, &toPlace)
        Swift.swap(&fromSuggestions, &toSuggestions)
    }
    
    func planRoute(to place: Journey.Place) async {
        await prepare()
        await useCurrentLocationAsFrom()
        selectTo(place)
        await calculateJourneys()
    }
    
    // MARK: - Calculate Journey
    
    func calculateJourneys() async {
        isCalculating = true
        error = nil
        
        guard let from = fromPlace, let to = toPlace else {
            isCalculating = false
            return
        }
        
        let fromPoint = journeyPoint(for: from)
        let toPoint = journeyPoint(for: to)
        
        let represents = isArrival ? IDFMService.DatetimeRepresents.arrival : .departure

        do {
            // Une seule requête suffit : Navitia calcule déjà, pour un même départ,
            // un itinéraire recommandé ainsi que plusieurs vraies alternatives
            // (moins de correspondances, moins de marche, itinéraire le plus rapide...).
            let results = try await idfmService.journeys(
                from: fromPoint,
                to: toPoint,
                datetime: departureDate,
                datetimeRepresents: represents,
                count: 10,
                directPath: .none
            )

            // Sécurité supplémentaire : même avec direct_path=none, on ne garde les
            // trajets 100% marche que s'il n'existe vraiment aucun trajet en
            // transport en commun (ex: destination très proche).
            let publicTransportJourneys = results.filter { journey in
                journey.sections.contains { $0.type == .publicTransport }
            }
            let candidateJourneys = publicTransportJourneys.isEmpty ? results : publicTransportJourneys

            // Sécurité : on ne garde qu'un itinéraire par "forme" de trajet
            // (même succession de lignes) pour éviter d'afficher deux fois le
            // même trajet si l'API renvoie une variante quasi identique.
            var seenRouteShapes: Set<String> = []
            var distinctJourneys: [Journey] = []

            for journey in candidateJourneys {
                let shape = routeShape(for: journey)
                guard !seenRouteShapes.contains(shape) else { continue }
                seenRouteShapes.insert(shape)
                distinctJourneys.append(journey)
            }

            self.journeys = Array(
                distinctJourneys.sorted { lhs, rhs in
                    let lhsDate = lhs.departureDate ?? .distantPast
                    let rhsDate = rhs.departureDate ?? .distantPast
                    return lhsDate < rhsDate
                }
                .prefix(3)
            )
        } catch {
            self.error = error
            self.journeys = []
        }

        isCalculating = false
    }
    
    var canCalculate: Bool { fromPlace != nil && toPlace != nil }

    /// Signature d'un itinéraire basée sur la succession des lignes empruntées.
    /// Deux trajets identiques mais partant à quelques minutes d'écart partagent
    /// la même signature ; deux vraies alternatives (lignes différentes,
    /// correspondances différentes) ont des signatures différentes.
    private func routeShape(for journey: Journey) -> String {
        let lineParts = journey.sections.compactMap { section -> String? in
            guard section.type == .publicTransport, let info = section.displayInformations else { return nil }
            // On priorise l'identifiant Navitia stable (lineId) sur le simple
            // code d'affichage : c'est l'identifiant faisant autorité pour une
            // ligne, garanti cohérent d'un appel API à l'autre.
            if !info.lineId.isEmpty { return info.lineId }
            if !info.code.isEmpty { return info.code }
            return section.mode
        }

        // On inclut aussi les horaires exacts (arrondis à la minute) dans la
        // clé : deux itinéraires avec les mêmes horaires ET la même
        // succession de lignes sont visuellement indiscernables pour
        // l'utilisateur, donc forcément des doublons — même si le libellé de
        // ligne renvoyé par l'API varie légèrement d'un appel à l'autre.
        let depMinute = journey.departureDate.map { Int($0.timeIntervalSince1970 / 60) } ?? 0
        let arrMinute = journey.arrivalDate.map { Int($0.timeIntervalSince1970 / 60) } ?? 0

        guard !lineParts.isEmpty else {
            // Trajet entièrement à pied / à vélo : on distingue par horaires
            return "direct_\(depMinute)_\(arrMinute)"
        }

        return "\(depMinute)_\(arrMinute)_" + lineParts.joined(separator: ">")
    }

    // FIX : Conversion stricte des points d'itinéraire pour l'API Navitia
    private func journeyPoint(for place: Journey.Place) -> JourneyPoint {
        // 1. Si un stopArea est directement fourni dans l'objet place
        if let stopArea = place.stopArea {
            return .stopArea(id: stopArea.id)
        }
        
        // 2. Si c'est un arrêt (stop_area) ou un point d'arrêt (stop_point)
        if place.embeddedType == "stop_area" || place.embeddedType == "stop_point" {
            return .stopArea(id: place.id)
        }

        // 3. Si c'est une adresse ou "Ma position", on utilise les coordonnées GPS
        if let coord = place.coord {
            return .coordinates(lat: coord.lat, lon: coord.lon)
        }

        // 4. Par défaut : ID brut
        return .stopArea(id: place.id)
    }
}

struct JourneyResultsSheet: View {
    @Bindable var viewModel: RoutesViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            JourneyResultsPage(viewModel: viewModel)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fermer") {
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
    }
}

// MARK: - Journey Results Page
// Page dédiée aux résultats d'une recherche d'itinéraire, ouverte depuis
// l'onglet Accueil (qui héberge maintenant directement le panneau de
// recherche). Même popup de détail qu'avant (.sheet + JourneyDetailView).

struct JourneyResultsPage: View {
    @Bindable var viewModel: RoutesViewModel

    private var title: String {
        guard !viewModel.fromQuery.isEmpty, !viewModel.toQuery.isEmpty else {
            return "Itinéraire"
        }
        return "\(viewModel.fromQuery) → \(viewModel.toQuery)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Sélecteur date/heure
                if viewModel.showDatePicker {
                    DateTimePicker(
                        date: $viewModel.departureDate,
                        isArrival: $viewModel.isArrival
                    )
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Résultats
                if viewModel.isCalculating {
                    JourneySkeletonList()
                } else if let error = viewModel.error {
                    ErrorView(error: error) {
                        Task { await viewModel.calculateJourneys() }
                    }
                    .padding()
                } else if !viewModel.journeys.isEmpty {
                    JourneyResultsList(journeys: viewModel.journeys) { journey in
                        viewModel.selectedJourney = journey
                    }
                    .padding(.horizontal)
                } else {
                    ContentUnavailableView(
                        "Aucun itinéraire trouvé",
                        systemImage: "map",
                        description: Text("Essaie à une autre heure ou avec d'autres points")
                    )
                    .padding(.top, 32)
                }
            }
            .padding(.vertical)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $viewModel.selectedJourney) { journey in
            JourneyDetailView(journey: journey)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: viewModel.showDatePicker)
    }
}

// MARK: - Journey Search Panel

struct JourneySearchPanel: View {
    @Bindable var viewModel: RoutesViewModel
    /// Appelé quand "Chercher" est tapé (avant même que les résultats
    /// n'arrivent) — utilisé par l'appelant pour naviguer vers la page de
    /// résultats immédiatement, qui affiche ensuite elle-même le squelette
    /// de chargement.
    var onSearch: () -> Void = {}
    @FocusState private var focusedField: RoutesViewModel.Field?
    @Query(sort: \FavoriteStop.dateAdded, order: .reverse) private var favoriteStops: [FavoriteStop]
    
    var body: some View {
        VStack(spacing: 0) {
            // De
            JourneySearchField(
                placeholder: "De...",
                text: $viewModel.fromQuery,
                icon: "circle.fill",
                iconColor: .idfmBlue,
                isActive: focusedField == .from,
                showCurrentLocation: true,
                isFocused: $focusedField,
                targetField: .from
            ) {
                Task { await viewModel.useCurrentLocationAsFrom() }
            }
            .task(id: viewModel.fromQuery) {
                let query = viewModel.fromQuery
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    viewModel.fromSuggestions = []
                    viewModel.isSearchingFrom = false
                    return
                }

                // Le texte a été rempli par une sélection (suggestion tapée,
                // ou bouton "Ma position") et correspond déjà exactement au
                // lieu retenu : pas besoin de relancer une recherche, ça ne
                // ferait que polluer les suggestions avec des résultats sans
                // rapport (ex: chercher "Ma position" comme une adresse).
                guard viewModel.fromPlace?.name != query else {
                    viewModel.fromSuggestions = []
                    viewModel.isSearchingFrom = false
                    return
                }

                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await viewModel.searchFrom(query)
            }
            
            Divider().padding(.leading, 40)
            
            // Vers
            JourneySearchField(
                placeholder: "Vers...",
                text: $viewModel.toQuery,
                icon: "mappin.circle.fill",
                iconColor: .idfmRed,
                isActive: focusedField == .to,
                showCurrentLocation: false,
                isFocused: $focusedField,
                targetField: .to
            ) { }
            .task(id: viewModel.toQuery) {
                let query = viewModel.toQuery
                guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    viewModel.toSuggestions = []
                    viewModel.isSearchingTo = false
                    return
                }

                guard viewModel.toPlace?.name != query else {
                    viewModel.toSuggestions = []
                    viewModel.isSearchingTo = false
                    return
                }

                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await viewModel.searchTo(query)
            }
            
            Divider()
            
            // Barre du bas: date + swap + rechercher
            HStack(spacing: 12) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        viewModel.showDatePicker.toggle()
                    }
                } label: {
                    Label(
                        viewModel.isArrival ? "Arriver à" : "Partir à",
                        systemImage: "clock"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.idfmBlue)
                }
                .buttonStyle(.plain)
                
                Text(viewModel.departureDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                Spacer()
                
                // Swap
                Button {
                    withAnimation { viewModel.swap() }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.idfmBlue)
                }
                .buttonStyle(.plain)
                
                // Chercher
                Button("Chercher") {
                    focusedField = nil
                    onSearch()
                    Task { await viewModel.calculateJourneys() }
                }
                .glassButtonStyle(prominent: true, tint: .idfmBlue)
                .controlSize(.small)
                .disabled(!viewModel.canCalculate || viewModel.isCalculating)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // Sélecteur date/heure natif : affiché directement ici, là où le
            // bouton "Partir à / Arriver à" se trouve, plutôt que sur la
            // page de résultats qui n'existe qu'après la recherche.
            if viewModel.showDatePicker {
                DateTimePicker(
                    date: $viewModel.departureDate,
                    isArrival: $viewModel.isArrival
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .glassCard(cornerRadius: 16)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: viewModel.showDatePicker)
        .onAppear {
            focusedField = viewModel.activeField
        }
        .onChange(of: focusedField) { _, newValue in
            viewModel.activeField = newValue
        }
        .onChange(of: viewModel.activeField) { _, newValue in
            if focusedField != newValue {
                focusedField = newValue
            }
        }

        // Suggestions
        if focusedField == .from {
            if !viewModel.fromSuggestions.isEmpty {
                SuggestionsDropdown(places: viewModel.fromSuggestions) { place in
                    viewModel.selectFrom(place)
                    focusedField = .to
                }
            } else if viewModel.fromQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !favoriteStops.isEmpty {
                FavoriteStopsQuickList(favorites: favoriteStops) { favorite in
                    viewModel.selectFrom(favoritePlace(favorite))
                    focusedField = .to
                }
            }
        } else if focusedField == .to {
            if !viewModel.toSuggestions.isEmpty {
                SuggestionsDropdown(places: viewModel.toSuggestions) { place in
                    viewModel.selectTo(place)
                    focusedField = nil
                }
            } else if viewModel.toQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !favoriteStops.isEmpty {
                FavoriteStopsQuickList(favorites: favoriteStops) { favorite in
                    viewModel.selectTo(favoritePlace(favorite))
                    focusedField = nil
                }
            }
        }
    }

    /// Convertit un arrêt favori en Journey.Place, directement utilisable par
    /// selectFrom/selectTo, pour proposer les favoris instantanément dans la
    /// recherche d'itinéraire (sans attendre une recherche API).
    private func favoritePlace(_ favorite: FavoriteStop) -> Journey.Place {
        Journey.Place(
            name: favorite.stopName,
            id: favorite.stopId,
            embeddedType: "stop_area",
            stopArea: nil,
            stopPoint: nil,
            address: nil,
            poi: nil,
            coord: Coordinates(lat: favorite.lat, lon: favorite.lon)
        )
    }
}

struct FavoriteStopsQuickList: View {
    let favorites: [FavoriteStop]
    let onSelect: (FavoriteStop) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Favoris")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 4)

            ForEach(favorites) { favorite in
                Button {
                    onSelect(favorite)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .frame(width: 24)

                        Text(favorite.customName ?? favorite.stopName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.plain)

                if favorite.id != favorites.last?.id {
                    Divider().padding(.leading, 52)
                }
            }
        }
        .glassCard(cornerRadius: 14)
    }
}

struct JourneySearchField: View {
    let placeholder: String
    @Binding var text: String
    let icon: String
    let iconColor: Color
    let isActive: Bool
    let showCurrentLocation: Bool
    var isFocused: FocusState<RoutesViewModel.Field?>.Binding? = nil
    var targetField: RoutesViewModel.Field? = nil
    var onTap: (() -> Void)? = nil
    let onCurrentLocation: () -> Void
    
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .frame(width: 24)

            if let isFocused, let targetField {
                TextField(placeholder, text: $text)
                    .font(.subheadline)
                    .focused(isFocused, equals: targetField)
                    .submitLabel(.search)
            } else {
                TextField(placeholder, text: $text)
                    .font(.subheadline)
                    .submitLabel(.search)
            }

            Spacer(minLength: 0)

            // Bouton séparé : "Ma position"
            if showCurrentLocation && text.isEmpty {
                Button {
                    onCurrentLocation()
                } label: {
                    Image(systemName: "location.fill")
                        .font(.caption)
                        .foregroundStyle(Color.idfmBlue)
                }
                .buttonStyle(.plain)
            } else if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(isActive ? Color.idfmBlue.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        .onTapGesture {
            if let targetField, let isFocused {
                isFocused.wrappedValue = targetField
            }
            onTap?()
        }
    }
}

struct SuggestionsDropdown: View {
    let places: [Journey.Place]
    let onSelect: (Journey.Place) -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(places, id: \.id) { place in
                HStack(spacing: 12) {
                    Button {
                        onSelect(place)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: embeddedTypeIcon(place.embeddedType))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(place.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(place.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()

                            Text(embeddedTypeLabel(place.embeddedType))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .adaptiveGlass(in: Capsule())
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)

                    if let stop = place.stopArea {
                        FavoriteStopButton(stop: stop)
                            .padding(.trailing, 16)
                    }
                }
                
                if places.last?.id != place.id {
                    Divider().padding(.leading, 52)
                }
            }
        }
        .glassCard(cornerRadius: 16)
    }
    
    private func embeddedTypeIcon(_ type: String) -> String {
        switch type {
        case "stop_area": return "tram.fill"
        case "address":   return "house.fill"
        case "poi":       return "mappin"
        default:          return "mappin.circle"
        }
    }

    private func embeddedTypeLabel(_ type: String) -> String {
        switch type {
        case "stop_area": return "Arrêt"
        case "address": return "Adresse"
        case "poi": return "Lieu"
        default: return "Point"
        }
    }
}

// MARK: - Date Time Picker

struct DateTimePicker: View {
    @Binding var date: Date
    @Binding var isArrival: Bool
    
    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: $isArrival) {
                Text("Partir à").tag(false)
                Text("Arriver avant").tag(true)
            }
            .pickerStyle(.segmented)
            
            DatePicker("", selection: $date, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.compact)
                .labelsHidden()
        }
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}

// MARK: - Journey Results

struct JourneyResultsList: View {
    let journeys: [Journey]
    let onSelect: (Journey) -> Void
    
    var body: some View {
        VStack(spacing: 10) {
            ForEach(Array(journeys.enumerated()), id: \.offset) { index, journey in
                JourneyCard(journey: journey, isRecommended: index == 0)
                    .onTapGesture { onSelect(journey) }
            }
        }
    }
}

struct JourneyCard: View {
    let journey: Journey
    var isRecommended: Bool = false
    
    var departureTime: String {
        journey.departureDate?.formatted(.dateTime.hour().minute()) ?? "--:--"
    }
    
    var arrivalTime: String {
        journey.arrivalDate?.formatted(.dateTime.hour().minute()) ?? "--:--"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isRecommended {
                Label("Recommandé", systemImage: "star.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.idfmBlue)
            } else {
                Text("Alternative")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            // En-tête: heure départ → arrivée, durée
            HStack {
                Text(departureTime)
                    .font(.title3.weight(.bold))
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(arrivalTime)
                    .font(.title3.weight(.bold))
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(journey.durationMinutes) min")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.idfmBlue)
                    Text("\(journey.nbTransfers) corresp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            // Timeline des sections
            ScrollView(.horizontal, showsIndicators: false) {
                JourneySectionsTimeline(sections: journey.sections)
            }
            
            // Infos CO2 + accessibilité
            HStack(spacing: 12) {
                if let co2 = journey.co2Emission {
                    Label(String(format: "%.0fg CO₂", co2.value), systemImage: "leaf.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                
                if journey.isAccessible {
                    Label("Accessible", systemImage: "figure.roll")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                
                if let fare = journey.fare, fare.found {
                    Spacer()
                    Text(fare.total.formattedPrice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}

// MARK: - Journey Sections Timeline

struct JourneySectionsTimeline: View {
    let sections: [Journey.Section]
    var badgeSize: LineBadgeView.BadgeSize = .medium
    
    var significantSections: [Journey.Section] {
        sections.filter { $0.type != .waiting && $0.type != .boarding && $0.type != .landing }
    }
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(significantSections) { section in
                SectionChip(section: section, badgeSize: badgeSize)
                
                if section.id != significantSections.last?.id {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 2)
                }
            }
        }
    }
}

struct SectionChip: View {
    let section: Journey.Section
    var badgeSize: LineBadgeView.BadgeSize = .medium
    
    var body: some View {
        switch section.type {
        case .publicTransport:
            if let info = section.displayInformations {
                LineBadgeView(line: nil, info: info, size: badgeSize)
            }
        case .streetNetwork, .transfer:
            HStack(spacing: 2) {
                Image(systemName: section.mode == "walking" ? "figure.walk" : "bicycle")
                    .font(.caption2)
                Text("\(section.durationMinutes)min")
                    .font(.caption2)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .adaptiveGlass(in: Capsule())
            .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

// MARK: - Journey Detail View

struct JourneyDetailView: View {
    let journey: Journey
    @Environment(\.dismiss) private var dismiss
    @State private var isTracking = false
    @State private var showFullScreenMap = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    
                    // En-tête résumé
                    JourneyDetailHeader(journey: journey)
                        .padding(.horizontal)

                    // Suivi dans la Dynamic Island / écran verrouillé
                    Button {
                        if isTracking {
                            JourneyActivityManager.shared.endTracking()
                            isTracking = false
                        } else {
                            JourneyActivityManager.shared.startTracking(journey: journey)
                            isTracking = JourneyActivityManager.shared.isTracking
                        }
                    } label: {
                        Label(
                            isTracking ? "Arrêter le suivi" : "Suivre ce trajet (Live Activity)",
                            systemImage: isTracking ? "stop.circle.fill" : "waveform.and.magnifyingglass"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .glassCard(cornerRadius: 14)
                    .foregroundStyle(isTracking ? .red : Color.idfmBlue)
                    .padding(.horizontal)
                    .onAppear {
                        isTracking = JourneyActivityManager.shared.isTracking(journey: journey)
                    }
                    
                    // Carte de la route — tap pour l'agrandir en plein écran
                    Button {
                        showFullScreenMap = true
                    } label: {
                        JourneyMapView(journey: journey)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.weight(.semibold))
                                    .padding(8)
                                    .adaptiveGlass(in: Circle())
                                    .padding(10)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                    
                    // Étapes détaillées
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(journey.sections) { section in
                            JourneySectionDetailRow(section: section)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical)
            }
            .navigationTitle("Détail de l'itinéraire")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                        .tint(.idfmBlue)
                }
            }
            .fullScreenCover(isPresented: $showFullScreenMap) {
                JourneyFullScreenMapView(journey: journey) {
                    showFullScreenMap = false
                }
            }
        }
    }
}

/// Carte plein écran de l'itinéraire, avec une croix Liquid Glass en haut à
/// gauche pour revenir à la fiche de détail.
struct JourneyFullScreenMapView: View {
    let journey: Journey
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            JourneyMapView(journey: journey)
                .ignoresSafeArea()

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .padding(10)
                    .adaptiveGlass(in: Circle())
            }
            .accessibilityLabel("Fermer")
            .padding(.leading, 16)
            .padding(.top, 16)
        }
    }
}

struct JourneyDetailHeader: View {
    let journey: Journey
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(journey.durationMinutes) minutes")
                        .font(.title2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    HStack(spacing: 6) {
                        if let dep = journey.departureDate {
                            Text(dep.formatted(.dateTime.hour().minute()))
                        }
                        Text("→")
                        if let arr = journey.arrivalDate {
                            Text(arr.formatted(.dateTime.hour().minute()))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("\(journey.nbTransfers) correspondance\(journey.nbTransfers > 1 ? "s" : "")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Ligne dédiée, scrollable horizontalement : avec plusieurs
            // correspondances, la succession de badges peut devenir plus
            // large que l'écran. En la sortant de la ligne de texte du haut
            // et en la rendant scrollable, elle ne pousse plus jamais le
            // reste du contenu hors de l'écran.
            ScrollView(.horizontal, showsIndicators: false) {
                JourneySectionsTimeline(sections: journey.sections, badgeSize: .large)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}

struct JourneyMapView: View {
    let journey: Journey
    
    var polylineCoordinates: [CLLocationCoordinate2D] {
        journey.sections.flatMap { $0.geojson?.clCoordinates ?? [] }
    }
    
    var body: some View {
        Map {
            if !polylineCoordinates.isEmpty {
                MapPolyline(coordinates: polylineCoordinates)
                    .stroke(Color.idfmBlue, lineWidth: 4)
            }
            // Marqueur départ
            if let from = journey.sections.first?.from?.coord {
                Annotation("Départ", coordinate: from.clCoordinate, anchor: .bottom) {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(Color.idfmBlue)
                        .background(Circle().fill(.white).padding(-3))
                }
            }
            // Marqueur arrivée
            if let to = journey.sections.last?.to?.coord {
                Annotation("Arrivée", coordinate: to.clCoordinate, anchor: .bottom) {
                    Image(systemName: "mappin.circle.fill")
                        .foregroundStyle(Color.idfmRed)
                        .font(.title2)
                }
            }
        }
        .mapStyle(.standard)
    }
}

struct JourneySectionDetailRow: View {
    let section: Journey.Section
    @State private var showStops = false

    var icon: String {
        switch section.type {
        case .publicTransport:  return section.displayInformations?.code ?? "tram"
        case .streetNetwork:    return section.mode == "walking" ? "figure.walk" : "bicycle"
        case .transfer:         return "figure.walk"
        case .waiting:          return "clock"
        default:                return "dot.circle"
        }
    }

    /// Arrêts intermédiaires uniquement (sans le premier ni le dernier,
    /// déjà affichés comme origine/destination de la section).
    private var intermediateStops: [Departure.StopDateTime] {
        guard let stops = section.stopDateTimes, stops.count > 2 else { return [] }
        return Array(stops.dropFirst().dropLast())
    }

    var body: some View {
        if section.type != .waiting {
            HStack(alignment: .top, spacing: 16) {
                // Timeline left
                VStack(spacing: 0) {
                    Circle()
                        .fill(sectionColor)
                        .frame(width: 12, height: 12)
                        .padding(.top, 4)
                    
                    Rectangle()
                        .fill(sectionColor.opacity(0.3))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
                .frame(width: 12)
                
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(section.from?.name ?? "Départ")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        if let dep = section.departureDate {
                            Text(dep.formatted(.dateTime.hour().minute()))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    
                    if section.type == .publicTransport {
                        if let info = section.displayInformations {
                            HStack(spacing: 8) {
                                LineBadgeView(line: nil, info: info, size: .large)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Direction \(info.direction)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("\(section.durationMinutes) min • \(section.stopDateTimes?.count ?? 0) arrêts")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    } else {
                        Label("\(section.durationMinutes) min à pied", systemImage: "figure.walk")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    
                    // Arrêts desservis, dépliables
                    if !intermediateStops.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showStops.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(showStops ? "Masquer les arrêts" : "Voir les \(intermediateStops.count) arrêt\(intermediateStops.count > 1 ? "s" : "") desservis")
                                    .font(.caption2.weight(.medium))
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .rotationEffect(.degrees(showStops ? 180 : 0))
                            }
                            .foregroundStyle(sectionColor)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)

                        if showStops {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(intermediateStops.enumerated()), id: \.offset) { _, stop in
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(sectionColor.opacity(0.5))
                                            .frame(width: 5, height: 5)
                                        Text(stop.stopPoint.name)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if let time = stop.departureDate {
                                            Text(time.formatted(.dateTime.hour().minute()))
                                                .font(.caption2)
                                                .foregroundStyle(stop.isCancelled ? .red : .secondary)
                                                .strikethrough(stop.isCancelled)
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 4)
                            .padding(.vertical, 4)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }
    
    var sectionColor: Color {
        switch section.type {
        case .publicTransport:
            return Color(hex: section.displayInformations?.color ?? "0064B0")
        case .streetNetwork, .transfer:
            return .secondary
        default:
            return .secondary
        }
    }
}

// MARK: - Skeleton

struct JourneySkeletonList: View {
    @State private var isAnimating = false
    
    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: 120, height: 28)
                        Spacer()
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: 60, height: 20)
                    }
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.15))
                                .frame(width: 44, height: 26)
                        }
                    }
                }
                .padding(14)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .padding(.horizontal)
        .opacity(isAnimating ? 0.4 : 1.0)
        .animation(.easeInOut(duration: 0.9).repeatForever(), value: isAnimating)
        .onAppear { isAnimating = true }
    }
}
