import CoreLocation
import MapsIndoors
import RouteSnappingCore

extension RouteLine {
    /// The line the directions renderer draws for a leg: the geometry of all its steps, joined, on the leg's floor.
    ///
    /// `nil` when the leg has fewer than two distinct points, as the renderer then draws nothing either.
    public init?(leg: MPRouteLeg) {
        let coordinates = leg.steps.flatMap { step in
            (step.geometry ?? []).map { CLLocationCoordinate2D(latitude: $0.lat.doubleValue, longitude: $0.lng.doubleValue) }
        }
        self.init(coordinates: coordinates, floorIndex: leg.end_location.zLevel.intValue)
    }
}
