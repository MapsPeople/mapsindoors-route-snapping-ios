import CoreLocation

/// A point on a ``LocalPlane``, in metres east (`x`) and north (`y`) of the plane's origin.
struct PlanePoint: Sendable, Equatable {
    var x: Double
    var y: Double

    static func - (lhs: PlanePoint, rhs: PlanePoint) -> PlanePoint {
        PlanePoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    func dot(_ other: PlanePoint) -> Double {
        x * other.x + y * other.y
    }

    var length: Double {
        (x * x + y * y).squareRoot()
    }
}

/// Maps coordinates to metres on a flat plane that touches the WGS 84 ellipsoid at an origin.
///
/// Over the size of a building the error is a few millimetres, far below positioning error, and it lets
/// projections onto the route be plain 2D vector maths.
struct LocalPlane: Sendable {
    private static let semiMajorAxis = 6_378_137.0
    private static let eccentricitySquared = 0.006_694_379_990_14

    let originLatitude: Double
    let originLongitude: Double
    private let metresPerDegreeLatitude: Double
    private let metresPerDegreeLongitude: Double

    init(origin: CLLocationCoordinate2D) {
        originLatitude = origin.latitude
        originLongitude = origin.longitude
        let phi = origin.latitude * .pi / 180
        let w = 1 - Self.eccentricitySquared * sin(phi) * sin(phi)
        // Meridional and prime-vertical radii of curvature at the origin.
        let meridional = Self.semiMajorAxis * (1 - Self.eccentricitySquared) / (w * w.squareRoot())
        let primeVertical = Self.semiMajorAxis / w.squareRoot()
        metresPerDegreeLatitude = meridional * .pi / 180
        metresPerDegreeLongitude = primeVertical * cos(phi) * .pi / 180
    }

    func point(for coordinate: CLLocationCoordinate2D) -> PlanePoint {
        PlanePoint(
            x: (coordinate.longitude - originLongitude) * metresPerDegreeLongitude,
            y: (coordinate.latitude - originLatitude) * metresPerDegreeLatitude
        )
    }

    func coordinate(for point: PlanePoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: originLatitude + point.y / metresPerDegreeLatitude,
            longitude: originLongitude + point.x / metresPerDegreeLongitude
        )
    }
}
