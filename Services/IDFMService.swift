import Foundation

// MARK: - IDFMService
// Service principal pour toutes les communications avec l'API PRIM / Navitia

actor IDFMService {
    private struct CacheEntry<Value> {
        let value: Value
        let expirationDate: Date

        var isValid: Bool {
            expirationDate > .now
        }
    }

    private struct DeparturesCacheKey: Hashable {
        let stopAreaId: String
        let count: Int
        let duration: Int
        let datetime: String
    }

    private struct NearbyStopsCacheKey: Hashable {
        let lat: Double
        let lon: Double
        let radius: Int
        let count: Int
        let modes: [TransportMode]
        let includeLines: Bool
    }

    private struct PlacesCacheKey: Hashable {
        let query: String
        let nearLat: Double?
        let nearLon: Double?
        let count: Int
        let types: [PlaceType]
    }
    
    // MARK: - Singleton
    static let shared = IDFMService()
    
    // MARK: - Configuration
    private let baseURL = "\(AppServerConfig.baseURL)/prim"
    private let coverage = "idfm"
    private let departuresCacheTTL: TimeInterval = 20
    private let nearbyStopsCacheTTL: TimeInterval = 45
    private let linesCacheTTL: TimeInterval = 600
    private let allLinesCacheTTL: TimeInterval = 3600
    private let placesCacheTTL: TimeInterval = 180
    private let disruptionsCacheTTL: TimeInterval = 60
    private let stopAreaCacheTTL: TimeInterval = 600
    
    // Session réseau avec URLCache standard
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024,   // 20 MB RAM
            diskCapacity: 100 * 1024 * 1024,     // 100 MB disque
            diskPath: "idfm_cache"
        )
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 45
        return URLSession(configuration: config)
    }()
    
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)

            if value.isEmpty {
                return Date.distantPast
            }

            if let date = IDFMDateFormatter.parse(value) {
                return date
            }

            if let date = IDFMService.iso8601Formatter.date(from: value) {
                return date
            }

            return Date.distantPast
        }
        return d
    }()
    
    private static let iso8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private var departuresCache: [DeparturesCacheKey: CacheEntry<[Departure]>] = [:]
    private var nearbyStopsCache: [NearbyStopsCacheKey: CacheEntry<[StopArea]>] = [:]
    private var linesCache: [String: CacheEntry<[Line]>] = [:]
    private var placesCache: [PlacesCacheKey: CacheEntry<[Journey.Place]>] = [:]
    private var disruptionsCache: [String: CacheEntry<[Disruption]>] = [:]
    private var disruptionsWithModesCache: [String: CacheEntry<(disruptions: [Disruption], modesByDisruptionId: [String: Set<TransportMode>], linesByDisruptionId: [String: [DisruptionLineReference]])>] = [:]
    private var stopAreaCache: [String: CacheEntry<StopArea>] = [:]
    private var allLinesCache: CacheEntry<[Line]>?

    private var inFlightDepartures: [DeparturesCacheKey: Task<[Departure], Error>] = [:]
    private var inFlightNearbyStops: [NearbyStopsCacheKey: Task<[StopArea], Error>] = [:]
    private var inFlightLines: [String: Task<[Line], Error>] = [:]
    private var inFlightPlaces: [PlacesCacheKey: Task<[Journey.Place], Error>] = [:]
    private var inFlightDisruptions: [String: Task<[Disruption], Error>] = [:]
    private var inFlightDisruptionsWithModes: Task<(disruptions: [Disruption], modesByDisruptionId: [String: Set<TransportMode>], linesByDisruptionId: [String: [DisruptionLineReference]]), Error>?
    private var inFlightStopAreas: [String: Task<StopArea, Error>] = [:]
    private var inFlightAllLines: Task<[Line], Error>?
    
    // MARK: - Init
    private init() {}

    func clearAllLocalCaches() {
        departuresCache.removeAll()
        nearbyStopsCache.removeAll()
        placesCache.removeAll()
        disruptionsCache.removeAll()
        disruptionsWithModesCache.removeAll()
        inFlightDisruptionsWithModes = nil
        linesCache.removeAll()
        stopAreaCache.removeAll()
        allLinesCache = nil
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    // MARK: - Departures (Prochains départs)
    
    func departures(
        from stopAreaId: String,
        count: Int = 20,
        duration: Int = 3600,
        datetime: Date = .now
    ) async throws -> [Departure] {
        let datetimeString = IDFMDateFormatter.format(datetime)
        let cacheKey = DeparturesCacheKey(
            stopAreaId: stopAreaId,
            count: count,
            duration: duration,
            datetime: datetimeString
        )

        if let cached = cachedValue(for: cacheKey, in: departuresCache) {
            return cached
        }

        if let task = inFlightDepartures[cacheKey] {
            return try await task.value
        }

        let task = Task<[Departure], Error> {
            var components = urlComponents(path: "/stop_areas/\(stopAreaId)/departures")
            components.queryItems = [
                .init(name: "count", value: "\(count)"),
                .init(name: "duration", value: "\(duration)"),
                .init(name: "datetime", value: datetimeString),
                .init(name: "depth", value: "2"),
                .init(name: "disable_geojson", value: "true"),
            ]

            let response: DeparturesResponse = try await self.fetch(components)
            return response.departures
        }

        inFlightDepartures[cacheKey] = task
        defer { inFlightDepartures[cacheKey] = nil }

        let departures = try await task.value
        departuresCache[cacheKey] = CacheEntry(
            value: departures,
            expirationDate: .now.addingTimeInterval(departuresCacheTTL)
        )
        return departures
    }
    
    func departures(
        from stopAreaId: String,
        forLine lineId: String,
        count: Int = 10
    ) async throws -> [Departure] {
        let all = try await departures(from: stopAreaId, count: 50)
        return Array(all.filter { $0.displayInformations.lineId == lineId }.prefix(count))
    }
    
    // MARK: - Nearby Stops (Arrêts proches)
    
    func nearbyStops(
        lat: Double,
        lon: Double,
        radius: Int = 800,
        count: Int = 20,
        modes: [TransportMode] = [],
        includeLines: Bool = true
    ) async throws -> [StopArea] {
        let sortedModes = modes.sorted { $0.rawValue < $1.rawValue }
        let cacheKey = NearbyStopsCacheKey(
            lat: lat,
            lon: lon,
            radius: radius,
            count: count,
            modes: sortedModes,
            includeLines: includeLines
        )

        if let cached = cachedValue(for: cacheKey, in: nearbyStopsCache) {
            return cached
        }

        if let task = inFlightNearbyStops[cacheKey] {
            return try await task.value
        }

        let task = Task<[StopArea], Error> {
            var components = urlComponents(path: "/coord/\(lon);\(lat)/places_nearby")
            var queryItems: [URLQueryItem] = [
                .init(name: "distance", value: "\(radius)"),
                .init(name: "count", value: "\(count)"),
                .init(name: "depth", value: "2"),
                .init(name: "type[]", value: "stop_area"),
                .init(name: "disable_geojson", value: "true"),
            ]
            
            for mode in sortedModes {
                queryItems.append(.init(name: "filter", value: "physical_mode.id=physical_mode:\(mode.navitiaPhysicalModeID)"))
            }

            components.queryItems = queryItems
            let response: PlacesNearbyResponse = try await self.fetch(components)
            let stops = response.placesNearby.compactMap { $0.stopArea }

            return await withTaskGroup(of: StopArea.self) { group in
                for stop in stops {
                    group.addTask { [self] in
                        guard includeLines, stop.lines.isEmpty else { return stop }

                        let lines = (try? await self.lines(forStop: stop.id)) ?? []
                        let modes = stop.modes.isEmpty
                            ? Array(Set(lines.map(\.mode)))
                            : stop.modes

                        return StopArea(
                            id: stop.id,
                            name: stop.name ?? stop.id,
                            label: stop.label ?? stop.name ?? stop.id,
                            coord: stop.coord,
                            lines: lines,
                            modes: modes,
                            administrativeRegions: stop.administrativeRegions
                        )
                    }
                }

                var enrichedStops: [StopArea] = []
                for await stop in group {
                    enrichedStops.append(stop)
                }

                let order = Dictionary(uniqueKeysWithValues: stops.enumerated().map { ($1.id, $0) })
                return enrichedStops.sorted {
                    (order[$0.id] ?? .max) < (order[$1.id] ?? .max)
                }
            }
        }

        inFlightNearbyStops[cacheKey] = task
        defer { inFlightNearbyStops[cacheKey] = nil }

        let stops = try await task.value
        nearbyStopsCache[cacheKey] = CacheEntry(
            value: stops,
            expirationDate: .now.addingTimeInterval(nearbyStopsCacheTTL)
        )
        return stops
    }
    
    // MARK: - Journey Planner (Calcul d'itinéraires)
    
    func journeys(
        from: JourneyPoint,
        to: JourneyPoint,
        datetime: Date = .now,
        datetimeRepresents: DatetimeRepresents = .departure,
        count: Int = 5,
        directPath: DirectPath = .none
    ) async throws -> [Journey] {
        var components = urlComponents(path: "/journeys")
        var queryItems: [URLQueryItem] = [
            .init(name: "from", value: from.navitiaId),
            .init(name: "to", value: to.navitiaId),
            .init(name: "datetime", value: IDFMDateFormatter.format(datetime)),
            .init(name: "datetime_represents", value: datetimeRepresents.rawValue),
            .init(name: "count", value: "\(count)"),
            .init(name: "depth", value: "3"),
            .init(name: "language", value: "fr-FR"),
            .init(name: "direct_path", value: directPath.rawValue)
        ]
        
        components.queryItems = queryItems
        let response: JourneysResponse = try await fetch(components)
        return response.journeys ?? []
    }
    
    enum DatetimeRepresents: String {
        case departure = "departure"
        case arrival   = "arrival"
    }
    
    enum DirectPath: String {
        case none     = "none"
        case only     = "only"
        case onlyWith = "only_with_alternatives"
    }
    
    // MARK: - Places Search (Autocomplétion)
    
    func places(
        query: String,
        near: Coordinates? = nil,
        count: Int = 10,
        types: [PlaceType] = [.stopArea, .stopPoint, .address, .poi, .adminRegion]
    ) async throws -> [Journey.Place] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        let cacheKey = PlacesCacheKey(
            query: trimmedQuery.lowercased(),
            nearLat: near?.lat,
            nearLon: near?.lon,
            count: count,
            types: types
        )

        if let cached = cachedValue(for: cacheKey, in: placesCache) {
            return cached
        }

        if let task = inFlightPlaces[cacheKey] {
            return try await task.value
        }

        let task = Task<[Journey.Place], Error> {
            var components = self.urlComponents(path: "/places")
            var queryItems: [URLQueryItem] = [
                .init(name: "q", value: trimmedQuery),
                .init(name: "count", value: "\(count)"),
                .init(name: "depth", value: "1"),
            ]
            
            for type in types {
                queryItems.append(.init(name: "type[]", value: type.rawValue))
            }

            if let near = near {
                queryItems.append(.init(name: "from", value: "\(near.lon);\(near.lat)"))
            }

            components.queryItems = queryItems
            let response: PlacesResponse = try await self.fetch(components)
            return response.places
        }

        inFlightPlaces[cacheKey] = task
        defer { inFlightPlaces[cacheKey] = nil }

        let places = try await task.value
        placesCache[cacheKey] = CacheEntry(
            value: places,
            expirationDate: .now.addingTimeInterval(placesCacheTTL)
        )
        return places
    }
    
    enum PlaceType: String {
        case stopArea    = "stop_area"
        case stopPoint   = "stop_point"
        case address     = "address"
        case poi         = "poi"
        case adminRegion = "administrative_region"
    }

    func searchStopAreas(
        query: String,
        near: Coordinates? = nil,
        count: Int = 12
    ) async throws -> [StopArea] {
        let places = try await places(
            query: query,
            near: near,
            count: count,
            types: [.stopArea, .stopPoint]
        )

        var stopAreasById: [String: StopArea] = [:]
        var orderedIDs: [String] = []
        var missingStopAreaIDs: [String] = []

        for place in places {
            if let stopArea = place.stopArea {
                if stopAreasById[stopArea.id] == nil {
                    orderedIDs.append(stopArea.id)
                }
                stopAreasById[stopArea.id] = stopArea
                continue
            }

            guard place.embeddedType == PlaceType.stopArea.rawValue else { continue }

            if stopAreasById[place.id] == nil {
                orderedIDs.append(place.id)
                missingStopAreaIDs.append(place.id)
            }
        }

        let fetchedStopAreas = await withTaskGroup(of: (String, StopArea?).self) { group in
            for stopAreaID in missingStopAreaIDs {
                group.addTask { [self] in
                    let stopArea = try? await self.stopArea(id: stopAreaID)
                    return (stopAreaID, stopArea)
                }
            }

            var resolvedStopAreas: [String: StopArea] = [:]
            for await (stopAreaID, stopArea) in group {
                if let stopArea {
                    resolvedStopAreas[stopAreaID] = stopArea
                }
            }
            return resolvedStopAreas
        }

        for (stopAreaID, stopArea) in fetchedStopAreas {
            stopAreasById[stopAreaID] = stopArea
        }

        return orderedIDs.compactMap { stopAreasById[$0] }
    }
    
    // MARK: - Lines
    
    func allLines(count: Int = 1000) async throws -> [Line] {
        if let allLinesCache, allLinesCache.isValid {
            return allLinesCache.value
        }

        if let inFlightAllLines {
            return try await inFlightAllLines.value
        }

        let task = Task<[Line], Error> {
            let pageSize = min(max(count, 1), 1000)
            var startPage = 0
            var allLines: [Line] = []
            var expectedTotal: Int?

            repeat {
                var components = self.urlComponents(path: "/lines")
                components.queryItems = [
                    .init(name: "count", value: "\(pageSize)"),
                    .init(name: "start_page", value: "\(startPage)"),
                    .init(name: "depth", value: "1"),
                    .init(name: "disable_geojson", value: "true"),
                ]

                let response: LinesResponse = try await self.fetch(components)
                allLines += response.lines
                expectedTotal = response.pagination?.totalResult

                guard response.pagination?.itemsOnPage ?? response.lines.count > 0 else {
                    break
                }

                startPage += 1
            } while allLines.count < (expectedTotal ?? allLines.count)

            var seenIDs = Set<String>()
            return allLines.filter { line in
                seenIDs.insert(line.id).inserted
            }
        }

        inFlightAllLines = task
        defer { inFlightAllLines = nil }

        let lines = try await task.value
        allLinesCache = CacheEntry(
            value: lines,
            expirationDate: .now.addingTimeInterval(allLinesCacheTTL)
        )
        return lines
    }
    
    func lines(forStop stopAreaId: String) async throws -> [Line] {
        if let cached = cachedValue(for: stopAreaId, in: linesCache) {
            return cached
        }

        if let task = inFlightLines[stopAreaId] {
            return try await task.value
        }

        let task = Task<[Line], Error> {
            var components = urlComponents(path: "/stop_areas/\(stopAreaId)/lines")
            components.queryItems = [
                .init(name: "depth", value: "1"),
                .init(name: "disable_geojson", value: "true"),
            ]

            let response: LinesResponse = try await self.fetch(components)
            return response.lines
        }

        inFlightLines[stopAreaId] = task
        defer { inFlightLines[stopAreaId] = nil }

        let lines = try await task.value
        linesCache[stopAreaId] = CacheEntry(
            value: lines,
            expirationDate: .now.addingTimeInterval(linesCacheTTL)
        )
        return lines
    }
    
    // MARK: - Stop Area Details
    
    func stopArea(id: String) async throws -> StopArea {
        if let cached = cachedValue(for: id, in: stopAreaCache) {
            return cached
        }

        if let task = inFlightStopAreas[id] {
            return try await task.value
        }

        let task = Task<StopArea, Error> {
            let components = self.urlComponents(path: "/stop_areas/\(id)")

            struct StopAreaResponse: Decodable {
                let stopAreas: [StopArea]
            }

            let response: StopAreaResponse = try await self.fetch(components)
            guard let stop = response.stopAreas.first else {
                throw IDFMError.notFound("Stop area \(id) not found")
            }
            return stop
        }

        inFlightStopAreas[id] = task
        defer { inFlightStopAreas[id] = nil }

        let stop = try await task.value
        stopAreaCache[id] = CacheEntry(
            value: stop,
            expirationDate: .now.addingTimeInterval(stopAreaCacheTTL)
        )
        return stop
    }
    
    // MARK: - Disruptions (Perturbations)
    
    func disruptions(forLine lineId: String? = nil) async throws -> [Disruption] {
        let cacheKey = lineId ?? "__all__"

        if let cached = cachedValue(for: cacheKey, in: disruptionsCache) {
            return cached
        }

        if let task = inFlightDisruptions[cacheKey] {
            return try await task.value
        }

        let task = Task<[Disruption], Error> {
            var path = "/line_reports/line_reports"
            if let lineId = lineId {
                path = "/lines/\(lineId)/line_reports"
            }
            
            var components = urlComponents(path: path)
            components.queryItems = [
                .init(name: "depth", value: "2"),
                .init(name: "count", value: "500"),
                .init(name: "disable_geojson", value: "true"),
            ]
            let response: LineReportsResponse = try await self.fetch(components)
            return response.disruptions
        }

        inFlightDisruptions[cacheKey] = task
        defer { inFlightDisruptions[cacheKey] = nil }

        let disruptions = try await task.value
        disruptionsCache[cacheKey] = CacheEntry(
            value: disruptions,
            expirationDate: .now.addingTimeInterval(disruptionsCacheTTL)
        )
        return disruptions
    }

    func disruptionsWithLineModes() async throws -> (disruptions: [Disruption], modesByDisruptionId: [String: Set<TransportMode>], linesByDisruptionId: [String: [DisruptionLineReference]]) {
        let cacheKey = "__all_with_modes__"

        if let cached = cachedValue(for: cacheKey, in: disruptionsWithModesCache) {
            return cached
        }

        if let task = inFlightDisruptionsWithModes {
            return try await task.value
        }

        let task = Task<(disruptions: [Disruption], modesByDisruptionId: [String: Set<TransportMode>], linesByDisruptionId: [String: [DisruptionLineReference]]), Error> {
            var startPage = 0
            var allLineReports: [LineReportsResponse.LineReport] = []
            var disruptionsMap: [String: Disruption] = [:]
            var expectedTotal: Int?

            repeat {
                var components = self.urlComponents(path: "/line_reports/line_reports")
                components.queryItems = [
                    .init(name: "depth", value: "2"),
                    .init(name: "count", value: "100"),
                    .init(name: "start_page", value: "\(startPage)"),
                    .init(name: "disable_geojson", value: "true"),
                ]

                let response: LineReportsResponse = try await self.fetch(components)
                allLineReports += response.lineReports
                
                for d in response.disruptions {
                    disruptionsMap[d.id] = d
                }
                
                expectedTotal = response.pagination?.totalResult

                guard response.lineReports.count > 0 else { break }
                startPage += 1
            } while allLineReports.count < (expectedTotal ?? allLineReports.count) && startPage < 10

            var modes: [String: Set<TransportMode>] = [:]
            var lines: [String: [DisruptionLineReference]] = [:]
            for report in allLineReports {
                for disruptionId in report.disruptionIds {
                    modes[disruptionId, default: []].insert(report.mode)
                    if !lines[disruptionId, default: []].contains(report.line) {
                        lines[disruptionId, default: []].append(report.line)
                    }
                }
            }

            return (Array(disruptionsMap.values), modes, lines)
        }

        inFlightDisruptionsWithModes = task
        defer { inFlightDisruptionsWithModes = nil }

        let result = try await task.value
        disruptionsWithModesCache[cacheKey] = CacheEntry(
            value: result,
            expirationDate: .now.addingTimeInterval(disruptionsCacheTTL)
        )
        return result
    }

    // MARK: - Private HTTP Layer
    
    private func fetch<T: Decodable>(_ components: URLComponents) async throws -> T {
        guard let url = components.url else {
            throw IDFMError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.setValue(AppServerConfig.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("true", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        do {
            let (data, response) = try await session.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw IDFMError.invalidResponse
            }
            
            switch httpResponse.statusCode {
            case 200...299:
                break
            case 401:
                throw IDFMError.unauthorized
            case 404:
                throw IDFMError.notFound("Resource not found")
            case 429:
                throw IDFMError.rateLimited
            case 500...599:
                throw IDFMError.serverError(httpResponse.statusCode)
            default:
                throw IDFMError.httpError(httpResponse.statusCode)
            }
            
            return try decoder.decode(T.self, from: data)
            
        } catch let error as IDFMError {
            throw error
        } catch let decodingError as DecodingError {
            print("🔴 ERREUR DÉCODAGE : \(decodingError)")
            throw IDFMError.decodingFailed(decodingError)
        } catch {
            throw IDFMError.networkError(error)
        }
    }
    
    private func urlComponents(path: String) -> URLComponents {
        let fallback = URL(string: baseURL).flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)
        } ?? URLComponents()

        guard let url = URL(string: "\(baseURL)\(path)") else {
            return fallback
        }

        return URLComponents(url: url, resolvingAgainstBaseURL: false) ?? fallback
    }

    private func cachedValue<Key, Value>(
        for key: Key,
        in cache: [Key: CacheEntry<Value>]
    ) -> Value? where Key: Hashable {
        guard let entry = cache[key], entry.isValid else {
            return nil
        }

        return entry.value
    }
}

// MARK: - Journey Point (Point de départ/arrivée)

nonisolated enum JourneyPoint {
    case coordinates(lat: Double, lon: Double)
    case stopArea(id: String)
    case address(id: String)
    case poi(id: String)
    
    var navitiaId: String {
        switch self {
        case .coordinates(let lat, let lon):
            return "\(lon);\(lat)"
        case .stopArea(let id):
            return id
        case .address(let id):
            return id
        case .poi(let id):
            return id
        }
    }
}

// MARK: - Décodage tolérant

nonisolated private struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [Element] = []

        while !container.isAtEnd {
            do {
                result.append(try container.decode(Element.self))
            } catch {
                _ = try? container.decode(JSONSkipValue.self)
            }
        }

        elements = result
    }
}

nonisolated private struct JSONSkipValue: Decodable {
    private struct AnyCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    init(from decoder: Decoder) throws {
        if var unkeyedContainer = try? decoder.unkeyedContainer() {
            while !unkeyedContainer.isAtEnd {
                _ = try? unkeyedContainer.decode(JSONSkipValue.self)
            }
            return
        }

        if let keyedContainer = try? decoder.container(keyedBy: AnyCodingKey.self) {
            for key in keyedContainer.allKeys {
                _ = try? keyedContainer.decode(JSONSkipValue.self, forKey: key)
            }
            return
        }

        _ = try? decoder.singleValueContainer()
    }
}

// MARK: - Line Reports

nonisolated struct DisruptionLineReference: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let shortName: String
    let mode: TransportMode
    let color: String
    let textColor: String
}

nonisolated struct LineReportsResponse: Decodable, Sendable {
    let lineReports: [LineReport]
    let disruptions: [Disruption]
    let pagination: DeparturesResponse.Pagination?

    private enum CodingKeys: String, CodingKey {
        case lineReports
        case disruptions
        case pagination
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lineReports = (try? container.decode(LossyArray<LineReport>.self, forKey: .lineReports))?.elements ?? []
        disruptions = (try? container.decode(LossyArray<Disruption>.self, forKey: .disruptions))?.elements ?? []
        pagination = try? container.decodeIfPresent(DeparturesResponse.Pagination.self, forKey: .pagination)
    }

    struct LineReport: Decodable, Sendable {
        let line: DisruptionLineReference
        let disruptionIds: [String]

        var lineId: String { line.id }
        var mode: TransportMode { line.mode }

        private enum CodingKeys: String, CodingKey {
            case line
            case links
            case ptObjects
        }

        private enum LineKeys: String, CodingKey {
            case id
            case name
            case shortName
            case code
            case color
            case textColor
            case physicalModes
            case commercialMode
            case links
        }

        private struct PartialMode: Decodable {
            let id: String?
            let name: String
        }

        private struct LinkItem: Decodable {
            let type: String?
            let rel: String?
            let id: String?

            var disruptionId: String? {
                let typeMatches = (type?.lowercased().contains("disruption") ?? false)
                    || (rel?.lowercased().contains("disruption") ?? false)
                guard typeMatches else { return nil }
                return id
            }
        }

        private struct LinkedEntity: Decodable {
            let links: [LinkItem]

            private enum CodingKeys: String, CodingKey {
                case links
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                links = try container.decodeIfPresent([LinkItem].self, forKey: .links) ?? []
            }
        }

        private struct LinkedPtObject: Decodable {
            let links: [LinkItem]

            private enum CodingKeys: String, CodingKey {
                case links
                case line
                case route
                case stopArea
                case stopPoint
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                var collectedLinks = try container.decodeIfPresent([LinkItem].self, forKey: .links) ?? []

                for key in [CodingKeys.line, .route, .stopArea, .stopPoint] {
                    if let linkedEntity = try? container.decodeIfPresent(LinkedEntity.self, forKey: key) {
                        collectedLinks += linkedEntity.links
                    }
                }

                links = collectedLinks
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            var resolvedLineId = ""
            var resolvedLineName = ""
            var resolvedShortName = ""
            var resolvedColor = "0064B0"
            var resolvedTextColor = "FFFFFF"
            var resolvedMode: TransportMode?
            var collectedLinks: [LinkItem] = []

            if let line = try? container.nestedContainer(keyedBy: LineKeys.self, forKey: .line) {
                resolvedLineId = (try? line.decode(String.self, forKey: .id)) ?? ""
                resolvedLineName = (try? line.decodeIfPresent(String.self, forKey: .name)) ?? resolvedLineId
                resolvedShortName = (try? line.decodeIfPresent(String.self, forKey: .shortName))
                    ?? (try? line.decodeIfPresent(String.self, forKey: .code))
                    ?? resolvedLineName
                resolvedColor = (try? line.decodeIfPresent(String.self, forKey: .color)) ?? resolvedColor
                resolvedTextColor = (try? line.decodeIfPresent(String.self, forKey: .textColor)) ?? resolvedTextColor

                if let physicalModes = try? line.decode([PartialMode].self, forKey: .physicalModes) {
                    resolvedMode = physicalModes.compactMap { pm -> TransportMode? in
                        if let id = pm.id, let m = TransportMode(navitiaPhysicalModeID: id) { return m }
                        return TransportMode(navitiaName: pm.name)
                    }.first
                }
                if resolvedMode == nil, let commercialMode = try? line.decode(PartialMode.self, forKey: .commercialMode) {
                    resolvedMode = (commercialMode.id.flatMap { TransportMode(navitiaPhysicalModeID: $0) })
                        ?? TransportMode(navitiaName: commercialMode.name)
                }

                if let lineLinks = try? line.decode([LinkItem].self, forKey: .links) {
                    collectedLinks += lineLinks
                }
            }

            if let topLevelLinks = try? container.decode([LinkItem].self, forKey: .links) {
                collectedLinks += topLevelLinks
            }
            if let ptObjects = try? container.decode([LinkedPtObject].self, forKey: .ptObjects) {
                collectedLinks += ptObjects.flatMap(\.links)
            }

            guard !resolvedLineId.isEmpty, let mode = resolvedMode else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Ligne ou mode introuvable")
                )
            }

            line = DisruptionLineReference(
                id: resolvedLineId,
                name: resolvedLineName.isEmpty ? resolvedLineId : resolvedLineName,
                shortName: resolvedShortName.isEmpty ? resolvedLineName : resolvedShortName,
                mode: mode,
                color: resolvedColor,
                textColor: resolvedTextColor
            )
            var seenDisruptionIds = Set<String>()
            disruptionIds = collectedLinks.compactMap(\.disruptionId).filter { id in
                seenDisruptionIds.insert(id).inserted
            }
        }
    }
}

nonisolated struct Disruption: Identifiable, Decodable, Sendable {
    let id: String
    let status: String
    let disruptionId: String?
    let impactId: String?
    let severity: Severity
    let applicationPeriods: [Period]
    let messages: [Message]
    let impactedObjects: [ImpactedObject]?
    let cause: String
    let category: String?
    let contributor: String?
    let tags: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case status
        case disruptionId
        case impactId
        case severity
        case applicationPeriods
        case messages
        case impactedObjects
        case cause
        case category
        case contributor
        case tags
    }
    
    var isActive: Bool {
        guard !applicationPeriods.isEmpty else {
            return status.lowercased() == "active"
        }

        let now = Date()
        return applicationPeriods.contains { period in
            guard let begin = period.begin else { return false }
            return begin <= now && (period.end == nil || period.end! >= now)
        }
    }

    var isCurrentOrUpcoming: Bool {
        guard status.lowercased() != "past" else { return false }

        guard !applicationPeriods.isEmpty else {
            return status.lowercased() == "active" || status.lowercased() == "future"
        }

        let now = Date()
        return applicationPeriods.contains { period in
            guard let end = period.end else {
                return (period.begin ?? .distantPast) >= now || status.lowercased() == "active"
            }
            return end >= now
        }
    }

    var isElevatorNotice: Bool {
        tags.contains {
            $0.folding(options: [.diacriticInsensitive], locale: .current).lowercased() == "ascenseur"
        }
    }

    var isTrafficRelevant: Bool {
        let trafficEffects: Set<String> = [
            "NO_SERVICE",
            "REDUCED_SERVICE",
            "SIGNIFICANT_DELAYS",
            "DELAYS",
            "MODIFIED_SERVICE",
            "DETOUR",
        ]

        return isCurrentOrUpcoming
            && !isElevatorNotice
            && trafficEffects.contains(severity.effect.uppercased())
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        disruptionId = try container.decodeIfPresent(String.self, forKey: .disruptionId)
        impactId = try container.decodeIfPresent(String.self, forKey: .impactId)
        severity = try container.decodeIfPresent(Severity.self, forKey: .severity) ?? .unknown
        applicationPeriods = try container.decodeIfPresent([Period].self, forKey: .applicationPeriods) ?? []
        messages = try container.decodeIfPresent([Message].self, forKey: .messages) ?? []
        impactedObjects = try container.decodeIfPresent([ImpactedObject].self, forKey: .impactedObjects)
        cause = try container.decodeIfPresent(String.self, forKey: .cause) ?? ""
        category = try container.decodeIfPresent(String.self, forKey: .category)
        contributor = try container.decodeIfPresent(String.self, forKey: .contributor)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
    }

    struct Severity: Decodable, Sendable {
        let name: String
        let color: String
        let priority: Int
        let effect: String

        static let unknown = Severity(
            name: "Information",
            color: "0064B0",
            priority: 0,
            effect: "UNKNOWN_EFFECT"
        )

        private enum CodingKeys: String, CodingKey {
            case name
            case color
            case priority
            case effect
        }

        init(name: String, color: String, priority: Int, effect: String) {
            self.name = name
            self.color = color
            self.priority = priority
            self.effect = effect
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? Self.unknown.name
            color = try container.decodeIfPresent(String.self, forKey: .color) ?? Self.unknown.color
            priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? Self.unknown.priority
            effect = try container.decodeIfPresent(String.self, forKey: .effect) ?? Self.unknown.effect
        }
    }
    
    struct Period: Decodable, Sendable {
        let begin: Date?
        let end: Date?

        private enum CodingKeys: String, CodingKey {
            case begin
            case end
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            
            if let beginDate = try? container.decodeIfPresent(Date.self, forKey: .begin), beginDate != .distantPast {
                begin = beginDate
            } else {
                begin = nil
            }
            
            if let endDate = try? container.decodeIfPresent(Date.self, forKey: .end), endDate != .distantPast {
                end = endDate
            } else {
                end = nil
            }
        }
    }
    
    struct Message: Decodable, Sendable {
        let text: String
        let channel: Channel?

        private enum CodingKeys: String, CodingKey {
            case text
            case channel
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            channel = try container.decodeIfPresent(Channel.self, forKey: .channel)
        }
        
        struct Channel: Decodable, Sendable {
            let id: String
            let name: String
            let contentType: String
            let types: [String]

            private enum CodingKeys: String, CodingKey {
                case id
                case name
                case contentType
                case types
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
                name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
                contentType = try container.decodeIfPresent(String.self, forKey: .contentType) ?? "text/plain"
                types = try container.decodeIfPresent([String].self, forKey: .types) ?? []
            }
        }
    }
    
    struct ImpactedObject: Decodable, Sendable {
        let type: String
        let id: String
        let name: String
        let stopAreaId: String?
        let mode: TransportMode?

        private enum CodingKeys: String, CodingKey {
            case type
            case id
            case name
            case stopAreaId
            case ptObject
        }

        private enum PtObjectKeys: String, CodingKey {
            case id
            case name
            case embeddedType
            case stopArea
            case line
        }

        private enum LineKeys: String, CodingKey {
            case id
            case name
            case physicalModes
            case commercialMode
        }

        private struct PartialMode: Decodable {
            let id: String?
            let name: String
        }

        private struct Resolved {
            var type: String
            var id: String
            var name: String
            var mode: TransportMode?
        }

        private static func resolve(from ptObject: KeyedDecodingContainer<PtObjectKeys>) -> Resolved {
            let embeddedType = (try? ptObject.decodeIfPresent(String.self, forKey: .embeddedType)) ?? nil
            let ptId = (try? ptObject.decodeIfPresent(String.self, forKey: .id)) ?? nil
            let ptName = (try? ptObject.decodeIfPresent(String.self, forKey: .name)) ?? nil

            guard embeddedType == "line",
                  let line = try? ptObject.nestedContainer(keyedBy: LineKeys.self, forKey: .line) else {
                return Resolved(
                    type: embeddedType ?? "unknown",
                    id: ptId ?? "",
                    name: ptName ?? (ptId ?? ""),
                    mode: nil
                )
            }

            let lineId = (try? line.decode(String.self, forKey: .id)) ?? ptId ?? ""
            let lineName = (try? line.decode(String.self, forKey: .name)) ?? ptName ?? lineId

            var resolvedMode: TransportMode?
            if let physicalModes = try? line.decode([PartialMode].self, forKey: .physicalModes) {
                resolvedMode = physicalModes.compactMap { pm -> TransportMode? in
                    if let id = pm.id, let m = TransportMode(navitiaPhysicalModeID: id) { return m }
                    return TransportMode(navitiaName: pm.name)
                }.first
            }
            if resolvedMode == nil, let commercialMode = try? line.decode(PartialMode.self, forKey: .commercialMode) {
                resolvedMode = (commercialMode.id.flatMap { TransportMode(navitiaPhysicalModeID: $0) })
                    ?? TransportMode(navitiaName: commercialMode.name)
            }

            return Resolved(type: "line", id: lineId, name: lineName, mode: resolvedMode)
        }

        init(from decoder: Decoder) throws {
            if let outer = try? decoder.container(keyedBy: CodingKeys.self),
               let ptObject = try? outer.nestedContainer(keyedBy: PtObjectKeys.self, forKey: .ptObject) {
                let resolved = ImpactedObject.resolve(from: ptObject)
                type = resolved.type
                id = resolved.id
                name = resolved.name
                mode = resolved.mode
                stopAreaId = nil
                return
            }

            if let flat = try? decoder.container(keyedBy: PtObjectKeys.self) {
                let resolved = ImpactedObject.resolve(from: flat)
                if !resolved.id.isEmpty {
                    type = resolved.type
                    id = resolved.id
                    name = resolved.name
                    mode = resolved.mode
                    stopAreaId = nil
                    return
                }
            }

            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? "unknown"
            id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
            stopAreaId = nil
            mode = nil
        }
    }
}

// MARK: - Errors

nonisolated enum IDFMError: LocalizedError {
    case invalidURL
    case invalidResponse
    case unauthorized
    case notFound(String)
    case rateLimited
    case serverError(Int)
    case httpError(Int)
    case decodingFailed(Error)
    case networkError(Error)
    case noData
    
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "URL invalide"
        case .invalidResponse:
            return "Réponse invalide du serveur"
        case .unauthorized:
            return "Clé API invalide ou manquante"
        case .notFound(let msg):
            return "Introuvable: \(msg)"
        case .rateLimited:
            return "Trop de requêtes, réessaie dans quelques secondes"
        case .serverError(let code):
            return "Erreur serveur (\(code))"
        case .httpError(let code):
            return "Erreur HTTP \(code)"
        case .decodingFailed(let error):
            return "Erreur de décodage: \(error.localizedDescription)"
        case .networkError(let error):
            return "Erreur réseau: \(error.localizedDescription)"
        case .noData:
            return "Aucune donnée disponible"
        }
    }
}
