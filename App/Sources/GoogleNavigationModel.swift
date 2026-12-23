import SwiftUI
import CoreLocation
import GoogleMaps
import GoogleNavigation

/// Owned by the app, not the navigation screen: changing pages must not stop guidance.
@MainActor
final class GoogleNavigationModel: NSObject, ObservableObject, GMSNavigatorListener, GMSMapViewDelegate, CLLocationManagerDelegate {
    @Published private(set) var message = "Choose a destination on the map"
    @Published private(set) var available = false
    @Published private(set) var ready = false
    @Published private(set) var routing = false
    @Published private(set) var active = false
    @Published private(set) var destinationName = "No destination selected"
    @Published private(set) var hasDestination = false
    private(set) var mapView: GMSMapView?
    private let locationManager = CLLocationManager()
    private var destination: GMSNavigationWaypoint?
    private var marker: GMSMarker?
    private var routeGeneration = 0
    private var configured = false
    var onScreen: ((LiveScreen?) -> Void)?
    var onStart: (() -> Void)?

    func configure() {
        guard !configured else { return }
        configured = true
        guard let key = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String,
              !key.isEmpty, !key.contains("$("), key != "YOUR_RESTRICTED_IOS_API_KEY" else {
            message = "Google navigation needs an API key in this build. Music works without it."
            return
        }
        guard GMSServices.provideAPIKey(key) else {
            message = "Google Maps rejected the API key configuration"
            return
        }
        let map = GMSMapView(options: GMSMapViewOptions())
        map.delegate = self
        map.settings.compassButton = true
        map.settings.myLocationButton = true
        mapView = map
        available = true
        locationManager.delegate = self
        GMSNavigationServices.showTermsAndConditionsDialogIfNeeded(withCompanyName: "ScooterLink") { [weak self] accepted in
            guard let self, accepted else { return }
            map.isNavigationEnabled = true
            map.travelMode = .driving
            map.navigator?.add(self)
            map.navigator?.sendsBackgroundNotifications = true
            self.ready = map.navigator != nil
            self.locationManager.requestWhenInUseAuthorization()
            self.message = "Hold a point on the map to choose a destination. Route mode: driving."
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            mapView?.isMyLocationEnabled = true
        case .denied, .restricted:
            stop()
            message = "Location access is required. Enable it in iPhone Settings."
        default: break
        }
    }

    func mapView(_ mapView: GMSMapView, didLongPressAt coordinate: CLLocationCoordinate2D) {
        choose(coordinate, name: String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
    }

    func mapView(_ mapView: GMSMapView, didTapPOIWithPlaceID placeID: String, name: String, location: CLLocationCoordinate2D) {
        choose(location, name: name, placeID: placeID)
    }

    private func choose(_ coordinate: CLLocationCoordinate2D, name: String, placeID: String? = nil) {
        guard !routing else { return }
        destination = placeID.flatMap { GMSNavigationWaypoint(placeID: $0, title: name) }
            ?? GMSNavigationWaypoint(location: coordinate, title: name)
        destinationName = name
        hasDestination = destination != nil
        marker?.map = nil
        marker = GMSMarker(position: coordinate)
        marker?.title = name
        marker?.map = mapView
        message = active ? "New destination selected. Start to replace the current route." : "Destination selected"
    }

    func start() {
        guard ready, !routing, let destination, let navigator = mapView?.navigator else { return }
        guard locationManager.authorizationStatus == .authorizedWhenInUse || locationManager.authorizationStatus == .authorizedAlways else {
            message = "Allow location access before starting navigation"
            locationManager.requestWhenInUseAuthorization()
            return
        }
        // Explicit user-started navigation; request background access only now.
        locationManager.requestAlwaysAuthorization()
        routeGeneration += 1
        let generation = routeGeneration
        navigator.isGuidanceActive = false
        navigator.clearDestinations()
        active = false
        routing = true
        message = "Calculating route…"
        publishStatus("Calculating route")
        navigator.setDestinations([destination]) { [weak self] status in
            guard let self, generation == self.routeGeneration else { return }
            self.routing = false
            guard status == .OK else {
                self.message = "Route unavailable (code \(status.rawValue)). Check location, connection and API configuration."
                self.publishStatus("Route unavailable")
                return
            }
            self.active = true
            navigator.isGuidanceActive = true
            self.mapView?.cameraMode = .following
            self.message = "Navigation active"
            self.onStart?()
        }
    }

    func stop() {
        routeGeneration += 1
        routing = false
        active = false
        mapView?.navigator?.isGuidanceActive = false
        mapView?.navigator?.clearDestinations()
        message = "Navigation stopped"
        onScreen?(nil)
    }

    func navigator(_ navigator: GMSNavigator, didUpdate navInfo: GMSNavigationNavInfo) {
        guard active else { return }
        switch navInfo.navState {
        case .enroute:
            guard let step = navInfo.currentStep else { publishStatus("Waiting for guidance"); return }
            let turn = DashManeuver.fromGoogle(rawValue: Int(step.maneuver.rawValue), exit: Int(step.roundaboutTurnNumber))
            let distance = DashManeuver.distance(navInfo.distanceToCurrentStepMeters)
            message = "\(turn.label) · \(distance) · \(step.simpleRoadName)"
            onScreen?(LiveScreen(header: "Google Maps", line1: "\(turn.label) \(distance)",
                line2: step.simpleRoadName.isEmpty ? step.fullInstructionText : step.simpleRoadName,
                leftAction: nil, rightAction: nil, colors: .theme, contentIcon: turn.icon))
        case .rerouting: publishStatus("Recalculating route")
        case .stopped:
            active = false
            message = "Navigation ended"
            onScreen?(nil)
        case .unknown: publishStatus("Waiting for guidance")
        @unknown default: publishStatus("Waiting for guidance")
        }
    }

    func navigator(_ navigator: GMSNavigator, didArriveAt waypoint: GMSNavigationWaypoint) {
        stop()
        message = "Arrived at destination"
        onScreen?(LiveScreen(header: "Google Maps", line1: "Arrived", line2: waypoint.title,
            leftAction: nil, rightAction: nil, colors: .theme, contentIcon: 40))
    }

    private func publishStatus(_ status: String) {
        onScreen?(LiveScreen(header: "Google Maps", line1: status, line2: nil,
            leftAction: nil, rightAction: nil, colors: .theme, contentIcon: 92))
    }
}

struct GoogleRouteMap: UIViewRepresentable {
    let map: GMSMapView
    func makeUIView(context: Context) -> GMSMapView { map }
    func updateUIView(_ uiView: GMSMapView, context: Context) {}
}

struct GoogleNavigationView: View {
    @EnvironmentObject private var navigation: GoogleNavigationModel
    @EnvironmentObject private var client: SABClient

    var body: some View {
        VStack(spacing: 12) {
            if let map = navigation.mapView {
                GoogleRouteMap(map: map).frame(minHeight: 260)
            }
            Text(navigation.destinationName).font(.headline)
            Text(navigation.message).font(.footnote).multilineTextAlignment(.center)
            HStack {
                Button("Start route", systemImage: "location.north.fill") { navigation.start() }
                    .disabled(!navigation.ready || !navigation.hasDestination || navigation.routing)
                Button("Stop", systemImage: "stop.fill") { navigation.stop() }
                    .disabled(!navigation.active && !navigation.routing)
            }.buttonStyle(.borderedProminent)
            Button("Show navigation on dash") { client.selectDashPage(.navigation) }
            Text("Select a place or hold a point on the map. Switching to Music does not stop this route.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle("Google Maps")
        .onAppear { navigation.configure() }
    }
}
