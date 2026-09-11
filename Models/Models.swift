import Foundation
import CoreLocation

// MARK: - Transport Mode

nonisolated enum TransportMode: String, Codable, CaseIterable, Sendable {
    case metro       = "Metro"
    case rer         = "RER"
    case tramway     = "Tramway"
    case bus         = "Bus"
    case noctilien   = "Noctilien"
    case transilien  = "Transilien"
    case orlyval     = "Orlyval"
    case cdgval      = "CDGVal"
    case funicular   = "Funicular"
    case navette     = "Navette"
    case railShuttle = "RailShuttle" // Orlyval + CDG VAL partagent ce mode physique côté API
    case train       = "Train"       // TER / Intercités
    case cableCar    = "CableCar"    // Téléphérique / télécabine
    
    // Préfixe pour les assets logo
    var assetPrefix: String { rawValue }

    /// Libellé affiché quand un passage atteint 0 minute ("à l'arrêt/en
    /// gare maintenant"). "Train en gare" n'a de sens que pour les modes
    /// ferrés (métro, RER, tram, transilien...) : pour un bus, un noctilien
    /// ou une navette (mode routier), on utilise un libellé neutre.
    var arrivedAtStopLabel: String {
        switch self {
        case .bus, .noctilien, .navette:
            return "À l'arrêt"
        default:
            return "Train en gare"
        }
    }

    /// Identifiant du "physical_mode" tel que renvoyé par l'API Navitia/IDFM
    /// (ex: "physical_mode:RapidTransit" pour le RER). C'est la source la
    /// plus fiable pour résoudre un mode : contrairement au "name" (qui peut
    /// être en français, combiné pour plusieurs lignes comme "Orlyval, CDG
    /// VAL", ou absent selon la langue), l'id est stable et univoque.
    var navitiaPhysicalModeID: String {
        switch self {
        case .metro:       return "Metro"
        case .rer:         return "RapidTransit"
        case .tramway:     return "Tramway"
        case .bus:         return "Bus"
        case .noctilien:   return "Bus"
        case .transilien:  return "LocalTrain"
        case .orlyval:     return "RailShuttle"
        case .cdgval:      return "RailShuttle"
        case .railShuttle: return "RailShuttle"
        case .funicular:   return "Funicular"
        case .navette:     return "Shuttle"
        case .train:       return "Train"
        case .cableCar:    return "SuspendedCableCar"
        }
    }

    /// Résolution PRIORITAIRE et fiable à partir de l'id structuré
    /// "physical_mode:XXX" renvoyé par l'API (ex: "physical_mode:RapidTransit").
    /// Doit toujours être essayé avant `init?(navitiaName:)`, qui repose sur
    /// des noms en langue naturelle beaucoup plus ambigus/incomplets.
    init?(navitiaPhysicalModeID rawId: String) {
        let id = rawId.replacingOccurrences(of: "physical_mode:", with: "")
        switch id {
        case "Metro":
            self = .metro
        case "RapidTransit":
            self = .rer
        case "Tramway":
            self = .tramway
        case "Bus":
            self = .bus
        case "LocalTrain":
            self = .transilien
        case "RailShuttle":
            self = .railShuttle
        case "Funicular", "Funiculaire":
            self = .funicular
        case "Shuttle":
            self = .navette
        case "Train":
            self = .train
        case "SuspendedCableCar":
            self = .cableCar
        default:
            return nil
        }
    }

    init?(navitiaName: String) {
        switch navitiaName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) {
        case "metro":
            self = .metro
        case "rer":
            self = .rer
        case "tramway", "tram":
            self = .tramway
        case "bus":
            self = .bus
        case "noctilien":
            self = .noctilien
        case "transilien", "train transilien":
            self = .transilien
        case "ter / intercites", "ter/intercites", "intercites", "train":
            self = .train
        case "orlyval":
            self = .orlyval
        case "cdgval", "cdg val":
            self = .cdgval
        // Nom combiné renvoyé par l'API pour le mode physique RailShuttle
        // ("Orlyval, CDG VAL") : les deux lignes concernées partagent ce
        // mode physique, donc on les résout vers le cas commun.
        case let name where name.contains("orlyval") || name.contains("cdg val") || name.contains("cdgval"):
            self = .railShuttle
        case "funicular", "funiculaire":
            self = .funicular
        case "navette", "shuttle":
            self = .navette
        case let name where name.contains("telepherique") || name.contains("telecabine"):
            self = .cableCar
        default:
            return nil
        }
    }
}

// MARK: - Line

nonisolated struct Line: Identifiable, Decodable, Hashable, Sendable {
    let id: String              // ex: "line:IDFM:C01371"
    let name: String            // ex: "1"
    let shortName: String       // ex: "1"
    let longName: String        // ex: "La Défense (Grande Arche) <> Château de Vincennes"
    let mode: TransportMode
    let color: String           // hex sans #, ex: "F2A800"
    let textColor: String       // hex sans #, ex: "000000"
    let network: String         // ex: "RATP"
    let physicalModes: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case shortName
        case code
        case longName
        case color
        case textColor
        case network
        case physicalModes
        case commercialMode
        case commercialModes
    }

    private struct PartialMode: Decodable {
        let id: String?
        let name: String
    }

    private struct PartialNetwork: Decodable {
        let name: String
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
            ?? container.decodeIfPresent(String.self, forKey: .code)
            ?? id

        let fallbackShortName = try container.decodeIfPresent(String.self, forKey: .code) ?? name
        shortName = try container.decodeIfPresent(String.self, forKey: .shortName) ?? fallbackShortName
        longName = try container.decodeIfPresent(String.self, forKey: .longName) ?? name
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? "0064B0"
        textColor = try container.decodeIfPresent(String.self, forKey: .textColor) ?? "FFFFFF"
        if let networkName = try? container.decode(String.self, forKey: .network) {
            network = networkName
        } else if let networkObject = try? container.decode(PartialNetwork.self, forKey: .network) {
            network = networkObject.name
        } else {
            network = "IDFM"
        }

        // L'API renvoie physical_modes comme un tableau d'objets {"id": "physical_mode:Metro", "name": "Métro"}.
        // On décode d'abord les objets complets pour pouvoir résoudre le mode via l'ID
        // (fiable et indépendant de la langue), puis via le name en secours.
        let physicalModeObjects = (try? container.decode([PartialMode].self, forKey: .physicalModes)) ?? []
        physicalModes = physicalModeObjects.map { $0.name }

        // Résolution prioritaire par l'ID structuré (physical_mode:Metro, physical_mode:RapidTransit...),
        // puis repli sur le name si l'ID est absent ou non reconnu.
        if let resolvedMode = physicalModeObjects.compactMap({ $0.id }).compactMap({ TransportMode(navitiaPhysicalModeID: $0) }).first {
            mode = resolvedMode
        } else if let rawName = physicalModeObjects.first?.name,
                  let resolvedMode = TransportMode(navitiaName: rawName) {
            mode = resolvedMode
        } else if let commercialMode = try? container.decode(PartialMode.self, forKey: .commercialMode),
                  let resolvedMode = TransportMode(navitiaPhysicalModeID: commercialMode.id ?? "") ?? TransportMode(navitiaName: commercialMode.name) {
            mode = resolvedMode
        } else if let commercialModes = try? container.decode([PartialMode].self, forKey: .commercialModes),
                  let resolvedMode = commercialModes.compactMap({ $0.id }).compactMap({ TransportMode(navitiaPhysicalModeID: $0) }).first ?? commercialModes.compactMap({ TransportMode(navitiaName: $0.name) }).first {
            mode = resolvedMode
        } else {
            mode = .bus
        }
    }
}

extension Line {
    /// Vrai si cette ligne est un service de bus de remplacement temporaire
    /// (travaux, interruption programmée...) plutôt qu'une vraie ligne de
    /// RER/Transilien/métro/tram. Ces lignes partagent souvent un nom très
    /// proche de la ligne réelle dans les données Navitia/IDFM (ex. "RER A"
    /// remplacée temporairement par des bus), ce qui les fait remonter dans
    /// une recherche par nom alors que l'utilisateur veut favoriser la
    /// vraie ligne.
    var isSubstitutionService: Bool {
        // Une ligne dont le MODE réel est le bus mais qui se nomme/décrit
        // comme une ligne ferrée (RER/Transilien/métro/tram) est presque
        // toujours un service de remplacement temporaire, pas une vraie
        // ligne de bus (une vraie ligne de bus ne s'appelle jamais "RER A").
        let haystack = [name, shortName, longName, network]
            .joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)

        let substitutionKeywords = ["remplacement", "substitution", " sub ", "travaux"]
        if substitutionKeywords.contains(where: { haystack.contains($0) }) {
            return true
        }

        if mode == .bus {
            let railKeywords = ["rer ", "transilien", "tram ", "metro ", "ligne rer"]
            if railKeywords.contains(where: { haystack.contains($0) }) {
                return true
            }
        }

        return false
    }
}

// MARK: - Stop Area

nonisolated struct StopArea: Identifiable, Decodable, Hashable, Sendable {
    let id: String              // ex: "stop_area:IDFM:71370"
    let name: String?
    let label: String?
    let coord: Coordinates
    let lines: [Line]
    let modes: [TransportMode]
    let administrativeRegions: [AdministrativeRegion]

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case label
        case coord
        case lines
        case modes
        case physicalModes
        case commercialModes
        case administrativeRegions
    }

    private struct PartialMode: Codable, Sendable {
        let id: String?
        let name: String
    }
    
    var clLocation: CLLocation {
        CLLocation(latitude: coord.lat, longitude: coord.lon)
    }
    
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: coord.lat, longitude: coord.lon)
    }
    
    var mainMode: TransportMode { modes.first ?? .bus }
    var shortName: String {
        if let name, !name.isEmpty {
            return name.components(separatedBy: " - ").first ?? name
        }
        return label ?? id
    }

    init(
        id: String,
        name: String,
        label: String,
        coord: Coordinates,
        lines: [Line] = [],
        modes: [TransportMode] = [],
        administrativeRegions: [AdministrativeRegion] = []
    ) {
        self.id = id
        self.name = name
        self.label = label
        self.coord = coord
        self.lines = lines
        self.modes = modes
        self.administrativeRegions = administrativeRegions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? nil
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? name
        coord = try container.decode(Coordinates.self, forKey: .coord)
        lines = try container.decodeIfPresent([Line].self, forKey: .lines) ?? []
        administrativeRegions = try container.decodeIfPresent([AdministrativeRegion].self, forKey: .administrativeRegions) ?? []

        if let decodedModes = try container.decodeIfPresent([TransportMode].self, forKey: .modes), !decodedModes.isEmpty {
            modes = decodedModes
        } else {
            let physicalModes = (try? container.decode([PartialMode].self, forKey: .physicalModes)) ?? []
            let commercialModes = (try? container.decode([PartialMode].self, forKey: .commercialModes)) ?? []
            // Résolution prioritaire par l'ID (physical_mode:Metro...), puis par le name.
            let resolvedModes = (physicalModes + commercialModes)
                .compactMap { pm -> TransportMode? in
                    if let id = pm.id, let m = TransportMode(navitiaPhysicalModeID: id) { return m }
                    return TransportMode(navitiaName: pm.name)
                }

            modes = resolvedModes.isEmpty ? [.bus] : Array(Set(resolvedModes))
        }
    }
}

// MARK: - Coordinates

nonisolated struct Coordinates: Codable, Hashable, Sendable {
    let lat: Double
    let lon: Double

    private enum CodingKeys: String, CodingKey {
        case lat
        case lon
    }
    
    var clLocation: CLLocation { CLLocation(latitude: lat, longitude: lon) }
    var clCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lat = try Self.decodeDouble(forKey: .lat, from: container)
        lon = try Self.decodeDouble(forKey: .lon, from: container)
    }

    private static func decodeDouble(
        forKey key: CodingKeys,
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> Double {
        if let value = try? container.decode(Double.self, forKey: key) {
            return value
        }

        if let stringValue = try? container.decode(String.self, forKey: key),
           let value = Double(stringValue.replacingOccurrences(of: ",", with: ".")) {
            return value
        }

        throw DecodingError.typeMismatch(
            Double.self,
            DecodingError.Context(
                codingPath: container.codingPath + [key],
                debugDescription: "Expected a numeric or string double value."
            )
        )
    }
}

// MARK: - Administrative Region

nonisolated struct AdministrativeRegion: Codable, Hashable, Sendable {
    let id: String
    let name: String
    let level: Int
    let label: String
    let zipCode: String?
    let coord: Coordinates
}

// MARK: - Departure

nonisolated struct Departure: Identifiable, Decodable, Sendable {
    let id: String
    let stopDateTime: StopDateTime
    let displayInformations: DisplayInformations
    let links: [Link]
    
    var line: Line? { nil } // À compléter via enrichissement

    private enum CodingKeys: String, CodingKey {
        case id
        case stopDateTime
        case displayInformations
        case links
        case stopPoint
        case route
    }

    private struct Route: Decodable, Sendable {
        let id: String
        let line: Line?
    }
    
    struct StopDateTime: Decodable, Sendable {
        let departureDateTime: String       // ex: "20240115T143000"
        let baseDepartureDateTime: String
        let stopPoint: StopPoint
        let additionalInformations: [String]

        private enum CodingKeys: String, CodingKey {
            case departureDateTime
            case baseDepartureDateTime
            case arrivalDateTime
            case baseArrivalDateTime
            case stopPoint
            case additionalInformations
        }
        
        var departureDate: Date? { IDFMDateFormatter.parse(departureDateTime) }
        var baseDepartureDate: Date? { IDFMDateFormatter.parse(baseDepartureDateTime) }
        
        var delay: TimeInterval {
            guard let dep = departureDate, let base = baseDepartureDate else { return 0 }
            return dep.timeIntervalSince(base)
        }
        
        var isDelayed: Bool { delay > 60 }
        var isCancelled: Bool { additionalInformations.contains("cancelled") }
        
        var minutesUntilDeparture: Int {
            guard let dep = departureDate else { return 0 }
            return max(0, Int(dep.timeIntervalSinceNow / 60))
        }

        init(
            departureDateTime: String,
            baseDepartureDateTime: String,
            stopPoint: StopPoint,
            additionalInformations: [String]
        ) {
            self.departureDateTime = departureDateTime
            self.baseDepartureDateTime = baseDepartureDateTime
            self.stopPoint = stopPoint
            self.additionalInformations = additionalInformations
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            departureDateTime = try container.decodeIfPresent(String.self, forKey: .departureDateTime)
                ?? container.decodeIfPresent(String.self, forKey: .arrivalDateTime)
                ?? ""
            baseDepartureDateTime = try container.decodeIfPresent(String.self, forKey: .baseDepartureDateTime)
                ?? container.decodeIfPresent(String.self, forKey: .baseArrivalDateTime)
                ?? departureDateTime
            stopPoint = try container.decodeIfPresent(StopPoint.self, forKey: .stopPoint)
                ?? StopPoint(id: "", name: "", coord: Coordinates(lat: 48.8566, lon: 2.3522))
            additionalInformations = try container.decodeIfPresent([String].self, forKey: .additionalInformations) ?? []
        }
    }
    
    struct StopPoint: Decodable, Sendable {
        let id: String
        let name: String
        let coord: Coordinates

        init(id: String, name: String, coord: Coordinates) {
            self.id = id
            self.name = name
            self.coord = coord
        }
    }
    
    struct DisplayInformations: Decodable, Sendable {
        let direction: String
        let lineId: String
        let lineName: String
        let network: String
        let physicalMode: String
        let commercialMode: String
        let color: String
        let textColor: String
        let code: String
        let description: String
        let equipments: [String]

        private enum CodingKeys: String, CodingKey {
            case direction
            case lineId
            case lineName
            case network
            case physicalMode
            case commercialMode
            case color
            case textColor
            case code
            case description
            case equipments
            case name
        }
        
        init(
            direction: String,
            lineId: String,
            lineName: String,
            network: String,
            physicalMode: String,
            commercialMode: String,
            color: String,
            textColor: String,
            code: String,
            description: String,
            equipments: [String]
        ) {
            self.direction = direction
            self.lineId = lineId
            self.lineName = lineName
            self.network = network
            self.physicalMode = physicalMode
            self.commercialMode = commercialMode
            self.color = color
            self.textColor = textColor
            self.code = code
            self.description = description
            self.equipments = equipments
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            direction = try container.decodeIfPresent(String.self, forKey: .direction) ?? ""
            lineId = try container.decodeIfPresent(String.self, forKey: .lineId) ?? ""
            lineName = try container.decodeIfPresent(String.self, forKey: .lineName)
                ?? container.decodeIfPresent(String.self, forKey: .name)
                ?? ""
            network = try container.decodeIfPresent(String.self, forKey: .network) ?? "IDFM"
            physicalMode = try container.decodeIfPresent(String.self, forKey: .physicalMode) ?? ""
            commercialMode = try container.decodeIfPresent(String.self, forKey: .commercialMode) ?? ""
            color = try container.decodeIfPresent(String.self, forKey: .color) ?? "0064B0"
            textColor = try container.decodeIfPresent(String.self, forKey: .textColor) ?? "FFFFFF"
            code = try container.decodeIfPresent(String.self, forKey: .code) ?? lineName
            description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
            equipments = try container.decodeIfPresent([String].self, forKey: .equipments) ?? []
        }
    }
    
    struct Link: Decodable, Sendable {
        let href: String
        let rel: String
        let type: String
        let id: String?
        let category: String?

        private enum CodingKeys: String, CodingKey {
            case href
            case rel
            case type
            case id
            case category
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            href = try container.decodeIfPresent(String.self, forKey: .href) ?? ""
            rel = try container.decodeIfPresent(String.self, forKey: .rel) ?? ""
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
            id = try container.decodeIfPresent(String.self, forKey: .id)
            category = try container.decodeIfPresent(String.self, forKey: .category)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let route = try container.decodeIfPresent(Route.self, forKey: .route)
        let topLevelStopPoint = try container.decodeIfPresent(StopPoint.self, forKey: .stopPoint)
        let rawStopDateTime = try container.decode(StopDateTime.self, forKey: .stopDateTime)
        links = try container.decodeIfPresent([Link].self, forKey: .links) ?? []

        let resolvedStopPoint = topLevelStopPoint ?? rawStopDateTime.stopPoint
        stopDateTime = StopDateTime(
            departureDateTime: rawStopDateTime.departureDateTime ,
            baseDepartureDateTime: rawStopDateTime.baseDepartureDateTime ,
            stopPoint: resolvedStopPoint,
            additionalInformations: rawStopDateTime.additionalInformations
        )

        let decodedDisplay = try container.decode(DisplayInformations.self, forKey: .displayInformations)
        let resolvedLineID = decodedDisplay.lineId.isEmpty
            ? route?.line?.id ?? links.first(where: { $0.type == "line" })?.id ?? ""
            : decodedDisplay.lineId
        let resolvedLineName = decodedDisplay.lineName.isEmpty
            ? route?.line?.name ?? decodedDisplay.code
            : decodedDisplay.lineName

        displayInformations = DisplayInformations(
            direction: decodedDisplay.direction,
            lineId: resolvedLineID,
            lineName: resolvedLineName,
            network: decodedDisplay.network,
            physicalMode: decodedDisplay.physicalMode,
            commercialMode: decodedDisplay.commercialMode,
            color: decodedDisplay.color,
            textColor: decodedDisplay.textColor,
            code: decodedDisplay.code,
            description: decodedDisplay.description,
            equipments: decodedDisplay.equipments
        )

        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? "\(resolvedLineID)-\(stopDateTime.departureDateTime)-\(resolvedStopPoint.id)"
    }
}

// MARK: - Journey (Itinéraire)

nonisolated struct Journey: Identifiable, Decodable, Sendable {
    let id: String?
    let duration: Int           // secondes
    let nbTransfers: Int
    let departureDateTime: String
    let arrivalDateTime: String
    let status: String
    let sections: [Section]
    let fare: Fare?
    let tags: [String]
    let co2Emission: Co2?
    
    var departureDate: Date? { IDFMDateFormatter.parse(departureDateTime) }
    var arrivalDate: Date? { IDFMDateFormatter.parse(arrivalDateTime) }
    var durationMinutes: Int { duration / 60 }
    
    var isAccessible: Bool { tags.contains("wheelchair") == false && sections.allSatisfy { $0.isAccessible } }
    
    struct Section: Identifiable, Decodable, Sendable {
        let id: String?
        let type: SectionType
        let mode: String?
        let duration: Int
        let departureDateTime: String
        let arrivalDateTime: String
        let from: Place?
        let to: Place?
        let displayInformations: Departure.DisplayInformations?
        let geojson: GeoJSON?
        let stopDateTimes: [Departure.StopDateTime]?
        let transferType: String?
        
        var isAccessible: Bool { true } // Simplification - à enrichir via API
        var departureDate: Date? { IDFMDateFormatter.parse(departureDateTime) }
        var arrivalDate: Date? { IDFMDateFormatter.parse(arrivalDateTime) }
        var durationMinutes: Int { duration / 60 }
        
        enum SectionType: String, Decodable {
            case publicTransport = "public_transport"
            case streetNetwork   = "street_network"
            case transfer        = "transfer"
            case waiting         = "waiting"
            case boarding        = "boarding"
            case landing         = "landing"
            case ridesharing     = "ridesharing"
            case onDemandTransport = "on_demand_transport"
            case crowFly = "crow_fly"
        }
    }
    
    struct Place: Identifiable, Decodable, Sendable {
        let name: String
        let id: String
        let embeddedType: String
        let stopArea: StopArea?
        let stopPoint: Departure.StopPoint?
        let address: Address?
        let poi: POI?
        let coord: Coordinates?

        var label: String {
            stopArea?.label ?? address?.label ?? poi?.label ?? name
        }
        
        enum EmbeddedType: String, Decodable {
            case stopArea    = "stop_area"
            case stopPoint   = "stop_point"
            case address     = "address"
            case poi         = "poi"
            case adminRegion = "administrative_region"
        }
    }
    
    struct Address: Decodable, Sendable {
        let id: String
        let name: String
        let label: String
        let coord: Coordinates
        let houseNumber: Int?
        let streetName: String?
    }
    
    struct POI: Decodable, Sendable {
        let id: String
        let name: String
        let label: String
        let coord: Coordinates
        let poiType: POIType
        
        struct POIType: Decodable, Sendable {
            let id: String
            let name: String
        }
    }
    
    struct GeoJSON: Decodable, Sendable {
        let type: String
        let coordinates: [[Double]]
        
        var clCoordinates: [CLLocationCoordinate2D] {
            coordinates.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
            }
        }
    }
    
    struct Fare: Decodable, Sendable {
        let total: Amount
        let found: Bool
        
        struct Amount: Decodable, Sendable {
            let value: String
            let currency: String

            /// L'API Navitia (PRIM) renvoie le prix en **centimes** avec
            /// `currency == "centime"` (ex. value "190" pour 1,90 €), et non
            /// en euros comme on pourrait le supposer. On convertit donc en
            /// euros avant formatage, sauf si l'API renvoie déjà un vrai
            /// code de devise ISO (ex. "EUR"), auquel cas la valeur est déjà
            /// dans l'unité principale.
            var formattedPrice: String {
                guard let raw = Double(value) else {
                    return "\(value) \(currency)"
                }

                let amountInEuros = currency.lowercased() == "centime" ? raw / 100 : raw

                let formatter = NumberFormatter()
                formatter.numberStyle = .currency
                formatter.locale = Locale(identifier: "fr_FR")
                formatter.currencyCode = "EUR"
                formatter.minimumFractionDigits = amountInEuros.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 2
                formatter.maximumFractionDigits = 2

                return formatter.string(from: NSNumber(value: amountInEuros)) ?? String(format: "%.2f €", amountInEuros)
            }
        }
    }
    
    struct Co2: Decodable, Sendable {
        let value: Double
        let unit: String
    }
}

// MARK: - API Response Wrappers

nonisolated struct DeparturesResponse: Decodable, Sendable {
    let departures: [Departure]
    let pagination: Pagination?
    let links: [Departure.Link]?
    let context: Context?
    let exceptions: [APIException]?
    
    struct Pagination: Decodable, Sendable {
        let startPage: Int
        let itemsOnPage: Int
        let itemsPerPage: Int
        let totalResult: Int
    }
    
    struct Context: Decodable, Sendable {
        let timezone: String
        let currentDatetime: String
    }
    
    struct APIException: Decodable, Sendable {
        let id: String
        let message: String
    }
}

nonisolated struct PlacesNearbyResponse: Decodable, Sendable {
    let placesNearby: [PlaceNearby]
    
    struct PlaceNearby: Decodable, Sendable {
        let id: String
        let name: String
        let label: String?
        let distance: String?
        let quality: Int?
        let stopArea: StopArea?
        let embeddedType: String
    }
}

nonisolated struct JourneysResponse: Decodable, Sendable {
    let journeys: [Journey]?
    let links: [Departure.Link]?
    let context: DeparturesResponse.Context?
    let exceptions: [DeparturesResponse.APIException]?
}

nonisolated struct LinesResponse: Decodable, Sendable {
    let lines: [Line]
    let pagination: DeparturesResponse.Pagination?
}

nonisolated struct PlacesResponse: Decodable, Sendable {
    let places: [Journey.Place]
}

