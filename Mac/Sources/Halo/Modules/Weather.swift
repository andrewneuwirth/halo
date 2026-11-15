import SwiftUI
import CoreLocation
import MapKit
import MacToolsKit

enum WeatherPlace: Codable, Equatable { case automatic, manual(name: String, lat: Double, lon: Double) }

struct WeatherReading: Codable, Equatable {
    var temp, feelsLike, high, low: Double
    var code: Int
    var isDay: Bool
    var place: String
    var fetched: Date
    /// For the lock screen's status line; absent in caches written before they were fetched.
    var aqi: Int? = nil               // US AQI, Open-Meteo air quality
    var sunrise: [Date]? = nil        // today and tomorrow
    var sunset: [Date]? = nil
}

enum WeatherState: Equatable { case loading, ready(WeatherReading), needsCity, failed(last: WeatherReading?) }

@MainActor @Observable
final class WeatherModule: HaloModule {
    let id = ModuleID.weather
    let title = "Weather"
    let symbol = "cloud.sun"
    let priority = 0
    private(set) var state = WeatherState.loading

    private static let interval: TimeInterval = 15 * 60    // Open-Meteo's own update interval
    /// Background refresh, so the lock screen's temperature, AQI and sunrise are never hours old. Never faster.
    private static let background: TimeInterval = 30 * 60

    @ObservationIgnored private var cache = WeatherCache()
    @ObservationIgnored private var token = 0              // a slow old response never overwrites a newer one
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    // Lazy: with a manual city CoreLocation is never touched.
    @ObservationIgnored private lazy var locator = Locator { [weak self] in self?.refresh(prompt: false) }

    init() {}

    func start(_ halo: HaloContext) {
        cache = WeatherCache.load()
        if let reading = cache.reading { state = .ready(reading) }
        // Every 30 min, on wake and on lock, when the reading is older than that. Never prompts for Location.
        refreshIfStale()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.background))
                self?.refreshIfStale()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        observers = [
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIfStale() }
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIfStale() }
            }),
        ]
    }

    func stop() {
        token += 1
        ticker?.cancel()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
    }

    /// The timer's slack keeps a reading fetched just after the last tick from waiting a whole extra round.
    private func refreshIfStale() {
        if let reading, Date.now.timeIntervalSince(reading.fetched) < Self.background - 60 { return }
        refresh(prompt: false)
    }

    func compactLeading(_ slot: PillSlot) -> AnyView {
        guard let reading else { return AnyView(EmptyView()) }
        return AnyView(Image(systemName: condition(code: reading.code, isDay: reading.isDay).symbol).symbolVariant(.fill))
    }

    func compactTrailing(_ slot: PillSlot) -> AnyView {
        guard let reading else { return AnyView(EmptyView()) }
        return AnyView(Text(degrees(reading.temp)))
    }

    func expanded() -> AnyView { AnyView(WeatherPage(module: self)) }

    func selfCheck() {
        let now = Date.now
        let forecast = #"{"current":{"interval":900,"temperature_2m":52.6,"apparent_temperature":50.2,"weather_code":65,"is_day":1},"daily":{"temperature_2m_max":[61.0],"temperature_2m_min":[48.3]}}"#
        precondition(WeatherAPI.reading(from: Data(forecast.utf8), place: "Cupertino", fetched: now)
            == WeatherReading(temp: 52.6, feelsLike: 50.2, high: 61, low: 48.3, code: 65, isDay: true, place: "Cupertino", fetched: now))
        precondition(WeatherAPI.reading(from: Data("{}".utf8), place: "", fetched: now) == nil)
        precondition(WeatherAPI.aqi(from: Data(#"{"current":{"time":1,"us_aqi":153.6}}"#.utf8)) == 154)
        precondition(WeatherAPI.aqi(from: Data(#"{"current":{"us_aqi":null}}"#.utf8)) == nil)
        let search = #"{"results":[{"name":"Cupertino","latitude":37.32,"longitude":-122.03,"admin1":"California"}]}"#
        precondition(WeatherAPI.spot(from: Data(search.utf8)) == Spot(name: "Cupertino", lat: 37.32, lon: -122.03))
        precondition(WeatherAPI.spot(from: Data(#"{"generationtime_ms":0.5}"#.utf8)) == nil)
        precondition(condition(code: 65, isDay: true) == ("cloud.heavyrain", "Heavy Rain"))
        precondition(condition(code: 0, isDay: false).symbol == "moon.stars")
        precondition(condition(code: 1234, isDay: true).symbol == "cloud")
        precondition(ageLabel(now, now: now + 20 * 60) == nil)
        precondition(ageLabel(now, now: now + 25 * 60) == "Updated 25 Min Ago")
        precondition(ageLabel(now, now: now + 3 * 3600) == "Updated 3 Hr Ago")
        precondition(degrees(-0.4) == "0°" && degrees(52.6) == "53°")
    }

    /// The reading to show: the latest, or the last one kept through a failure. Also the lock screen's.
    var reading: WeatherReading? {
        switch state {
        case .ready(let reading), .failed(last: let reading?): reading
        default: nil
        }
    }

    /// The Weather tab just opened: refresh past 15 min. The only place the Location prompt may be raised;
    /// the background refresh (30 min, wake, lock) never asks.
    fileprivate func opened() {
        if case .ready(let reading) = state, Date.now.timeIntervalSince(reading.fetched) < Self.interval { return }
        refresh(prompt: true)
    }

    private func refresh(prompt: Bool) {
        token += 1
        let token = token
        Task { await load(token, prompt: prompt) }
    }

    private func load(_ token: Int, prompt: Bool) async {
        var spot: Spot?
        let city = UserDefaults.standard.string(forKey: "weatherCity")?.trimmingCharacters(in: .whitespaces) ?? ""
        if !city.isEmpty {
            if cache.city == city, case .manual(let name, let lat, let lon) = cache.place {
                spot = Spot(name: name, lat: lat, lon: lon)
            } else if let found = await WeatherAPI.geocode(city) {
                guard token == self.token else { return }
                cache.city = city
                cache.place = .manual(name: found.name, lat: found.lat, lon: found.lon)
                spot = found
            }
        } else {
            switch await locator.fix(prompt: prompt) {
            case .unasked:
                return      // not asked yet: wait for the tab to open
            case .denied:
                if token == self.token { set(.needsCity) }
                return
            case .found(let location):
                let name = await Locator.name(location)
                guard token == self.token else { return }
                cache.spot = Spot(name: name ?? cache.spot?.name ?? "Current Location",
                                  lat: location.coordinate.latitude, lon: location.coordinate.longitude)
            case .failed:
                break       // fall back to the last coordinates
            }
            guard token == self.token else { return }
            cache.city = nil
            cache.place = .automatic
            spot = cache.spot
        }

        var reading: WeatherReading?
        if let spot { reading = await WeatherAPI.reading(at: spot) }
        guard token == self.token else { return }
        if let reading {
            cache.reading = reading
            cache.save()
            set(.ready(reading))
        } else {
            set(.failed(last: cache.reading))
        }
    }

    private func set(_ new: WeatherState) {
        guard new != state else { return }
        withAnimation(HaloMotion.nudge) { state = new }
    }
}

// MARK: - Pure pieces

private struct Spot: Codable, Equatable { var name: String; var lat, lon: Double }

/// HaloPaths.support/weather.json: the last reading and the resolved coordinates.
private struct WeatherCache: Codable {
    var reading: WeatherReading?
    var place = WeatherPlace.automatic
    var city: String?       // the weatherCity value `place` was geocoded from
    var spot: Spot?         // the last CoreLocation fix, used when a later one fails

    private static let file = HaloPaths.support.appendingPathComponent("weather.json")

    static func load() -> WeatherCache {
        (try? JSONDecoder().decode(WeatherCache.self, from: Data(contentsOf: file))) ?? WeatherCache()
    }

    func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }
}

/// WMO weather code to SF Symbol (unfilled name; views add the fill) and Title Case name.
func condition(code: Int, isDay: Bool) -> (symbol: String, name: String) {
    switch code {
    case 0: (isDay ? "sun.max" : "moon.stars", "Clear")
    case 1: (isDay ? "sun.max" : "moon.stars", "Mostly Clear")
    case 2: (isDay ? "cloud.sun" : "cloud.moon", "Partly Cloudy")
    case 3: ("cloud", "Overcast")
    case 45, 48: ("cloud.fog", "Fog")
    case 51, 53, 55: ("cloud.drizzle", "Drizzle")
    case 56, 57: ("cloud.sleet", "Freezing Drizzle")
    case 61: ("cloud.rain", "Light Rain")
    case 63: ("cloud.rain", "Rain")
    case 65: ("cloud.heavyrain", "Heavy Rain")
    case 66, 67: ("cloud.sleet", "Freezing Rain")
    case 71: ("cloud.snow", "Light Snow")
    case 73: ("cloud.snow", "Snow")
    case 75: ("cloud.snow", "Heavy Snow")
    case 77: ("cloud.snow", "Snow Grains")
    case 80, 81: (isDay ? "cloud.sun.rain" : "cloud.moon.rain", "Showers")
    case 82: ("cloud.heavyrain", "Heavy Showers")
    case 85, 86: ("cloud.snow", "Snow Showers")
    case 95: ("cloud.bolt.rain", "Thunderstorm")
    case 96, 99: ("cloud.hail", "Thunderstorm With Hail")
    default: ("cloud", "Unknown")
    }
}

/// nil until the reading is older than 20 minutes.
private func ageLabel(_ fetched: Date, now: Date) -> String? {
    let minutes = Int(now.timeIntervalSince(fetched) / 60)
    guard minutes > 20 else { return nil }
    if minutes < 120 { return "Updated \(minutes) Min Ago" }
    if minutes < 48 * 60 { return "Updated \(minutes / 60) Hr Ago" }
    return "Updated \(minutes / (24 * 60)) Days Ago"
}

func degrees(_ value: Double) -> String { "\(Int(value.rounded()))°" }

// MARK: - Open-Meteo

private enum WeatherAPI {
    private struct Forecast: Decodable {
        struct Current: Decodable { var temperature_2m, apparent_temperature: Double; var weather_code, is_day: Int }
        struct Daily: Decodable { var temperature_2m_max, temperature_2m_min: [Double]; var sunrise, sunset: [Double]? }
        var current: Current
        var daily: Daily
    }

    private struct Search: Decodable {
        struct Hit: Decodable { var name: String; var latitude, longitude: Double }
        var results: [Hit]?     // absent when nothing matches
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true      // a refresh on wake outlives the Wi-Fi reconnect
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    static func geocode(_ city: String) async -> Spot? {
        await get("geocoding-api.open-meteo.com", "/v1/search", ["name": city, "count": "1", "format": "json"])
            .flatMap(spot(from:))
    }

    static func reading(at spot: Spot) async -> WeatherReading? {
        let place = ["latitude": String(spot.lat), "longitude": String(spot.lon)]
        // Air quality rides along; a failure there only leaves it out.
        let airQuery: [String: String] = place.merging(["current": "us_aqi"]) { $1 }
        async let air: Data? = get("air-quality-api.open-meteo.com", "/v1/air-quality", airQuery)
        let forecastQuery: [String: String] = place.merging([
            "current": "temperature_2m,apparent_temperature,weather_code,is_day",
            "daily": "temperature_2m_max,temperature_2m_min,sunrise,sunset",
            "forecast_days": "2", "timezone": "auto", "timeformat": "unixtime",
            "temperature_unit": Locale.current.measurementSystem == .us ? "fahrenheit" : "celsius",
        ]) { $1 }
        // Self.: the local `reading` shadows the static func, which crashed Xcode 26.6's compiler.
        let forecast: Data? = await get("api.open-meteo.com", "/v1/forecast", forecastQuery)
        var reading: WeatherReading? = forecast.flatMap { Self.reading(from: $0, place: spot.name, fetched: .now) }
        reading?.aqi = await air.flatMap(Self.aqi(from:))
        return reading
    }

    static func aqi(from data: Data) -> Int? {
        struct Air: Decodable { struct Current: Decodable { var us_aqi: Double? }; var current: Current }
        return (try? JSONDecoder().decode(Air.self, from: data))?.current.us_aqi.map { Int($0.rounded()) }
    }

    static func spot(from data: Data) -> Spot? {
        guard let hit = (try? JSONDecoder().decode(Search.self, from: data))?.results?.first else { return nil }
        return Spot(name: hit.name, lat: hit.latitude, lon: hit.longitude)
    }

    static func reading(from data: Data, place: String, fetched: Date) -> WeatherReading? {
        guard let reply = try? JSONDecoder().decode(Forecast.self, from: data),
              let high = reply.daily.temperature_2m_max.first, let low = reply.daily.temperature_2m_min.first
        else { return nil }
        return WeatherReading(temp: reply.current.temperature_2m, feelsLike: reply.current.apparent_temperature,
                              high: high, low: low, code: reply.current.weather_code,
                              isDay: reply.current.is_day == 1, place: place, fetched: fetched,
                              sunrise: reply.daily.sunrise?.map(Date.init(timeIntervalSince1970:)),
                              sunset: reply.daily.sunset?.map(Date.init(timeIntervalSince1970:)))
    }

    private static func get(_ host: String, _ path: String, _ query: [String: String]) async -> Data? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url, let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

// MARK: - CoreLocation

/// One-shot location. A newer request ends an older one as .failed, which its caller drops by token.
@MainActor
private final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    enum Fix { case found(CLLocation), denied, unasked, failed }

    private let manager = CLLocationManager()
    private let onChange: () -> Void        // permission changed while nobody was waiting
    private var waiting: CheckedContinuation<Fix, Never>?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func fix(prompt: Bool) async -> Fix {
        finish(.failed)
        let status = manager.authorizationStatus
        switch status {
        case .denied, .restricted: return .denied
        case .notDetermined where !prompt: return .unasked
        default: break
        }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            if status == .notDetermined { manager.requestWhenInUseAuthorization() } else { manager.requestLocation() }
        }
    }

    static func name(_ location: CLLocation) async -> String? {
        let items = try? await MKReverseGeocodingRequest(location: location)?.mapItems
        return items?.first?.addressRepresentations?.cityName
    }

    private func finish(_ fix: Fix) {
        waiting?.resume(returning: fix)
        waiting = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard waiting != nil else { return onChange() }
        switch manager.authorizationStatus {
        case .notDetermined: break                  // the prompt is still up
        case .denied, .restricted: finish(.denied)
        default: manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let location = locations.last { finish(.found(location)) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(.failed)
    }
}

// MARK: - Views

private struct WeatherPage: View {
    let module: WeatherModule

    var body: some View {
        Group {
            switch module.state {
            case .loading:
                HaloEmptyState("cloud", "Loading Weather")
            case .needsCity:
                HaloEmptyState("location.slash", "Location Is Off", actionTitle: "Open Location Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                }
            case .failed(last: nil):
                HaloEmptyState("wifi.slash", "Weather Unavailable")
            case .ready(let reading), .failed(last: let reading?):
                WeatherReadingView(reading: reading)
            }
        }
        .task { module.opened() }
    }
}

private struct WeatherReadingView: View {
    let reading: WeatherReading

    var body: some View {
        let look = condition(code: reading.code, isDay: reading.isDay)
        HStack(spacing: MT.Space.s18) {
            HStack(spacing: MT.Space.s8) {
                Image(systemName: look.symbol)
                    .symbolVariant(.fill)
                    .symbolRenderingMode(.hierarchical)
                    .font(HaloType.glyphHero)
                    .contentTransition(.symbolEffect(.replace))
                Text(degrees(reading.temp))
                    .font(HaloType.display)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(Color.mtInk)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: MT.Space.s4) {
                Text(reading.place).font(HaloType.title).foregroundStyle(Color.mtInk)
                Text(look.name).font(HaloType.body).foregroundStyle(Color.mtInkMuted)
                HStack(spacing: MT.Space.s10) {
                    Text("H \(degrees(reading.high))")
                    Text("L \(degrees(reading.low))")
                }
                .font(HaloType.caption).foregroundStyle(Color.mtInk)
                Text("Feels Like \(degrees(reading.feelsLike))").font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
            }
            .lineLimit(1)
            .contentTransition(.numericText())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            // Re-read each minute so the age appears and counts up while the page stays open.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let age = ageLabel(reading.fetched, now: context.date) {
                    Text(age)
                        .font(HaloType.label)
                        .textCase(.uppercase)
                        .tracking(HaloType.labelTracking)
                        .foregroundStyle(Color.mtInkMuted)
                        .lineLimit(1)
                }
            }
        }
        .animation(MT.Motion.allowed(MT.Motion.value), value: reading)
        .accessibilityElement(children: .combine)
    }
}
