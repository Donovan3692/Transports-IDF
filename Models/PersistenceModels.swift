import Foundation
import SwiftData

@Model
final class FavoriteStop {
    var stopId: String
    var stopName: String
    var lat: Double
    var lon: Double
    var dateAdded: Date
    var customName: String?
    var notificationsEnabled: Bool = false

    init(stop: StopArea) {
        self.stopId = stop.id
        self.stopName = stop.name ?? stop.id
        self.lat = stop.coord.lat
        self.lon = stop.coord.lon
        self.dateAdded = .now
        self.notificationsEnabled = false
    }
}

@Model
final class FavoriteLine {
    var lineId: String
    var lineName: String
    var lineColor: String
    var mode: String
    var dateAdded: Date
    var notificationsEnabled: Bool = false

    init(line: Line) {
        self.lineId = line.id
        self.lineName = line.name
        self.lineColor = line.color
        self.mode = line.mode.rawValue
        self.dateAdded = .now
        self.notificationsEnabled = false
    }
}

@Model
final class CachedDeparture {
    var stopId: String
    var lineId: String
    var direction: String
    var departureTime: Date
    var delay: Int
    var isCancelled: Bool
    var cachedAt: Date

    init(stopId: String, lineId: String, direction: String, departureTime: Date, delay: Int = 0, isCancelled: Bool = false) {
        self.stopId = stopId
        self.lineId = lineId
        self.direction = direction
        self.departureTime = departureTime
        self.delay = delay
        self.isCancelled = isCancelled
        self.cachedAt = .now
    }
}

@Model
final class RecentSearch {
    var query: String
    var type: String
    var placeId: String
    var date: Date

    init(query: String, type: String, placeId: String) {
        self.query = query
        self.type = type
        self.placeId = placeId
        self.date = .now
    }
}
