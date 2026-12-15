// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MapsIndoorsRouteSnapping",
    platforms: [.iOS(.v16)],
    products: [
        // Pure snapping logic, no MapsIndoors dependency.
        .library(name: "RouteSnappingCore", targets: ["RouteSnappingCore"]),
        // Position-provider wrapper for the MapsIndoors SDK.
        .library(name: "MapsIndoorsRouteSnapping", targets: ["MapsIndoorsRouteSnapping"]),
    ],
    dependencies: [
        .package(url: "https://github.com/MapsPeople/mapsindoors-core-ios.git", .upToNextMajor(from: "4.26.1"))
    ],
    targets: [
        .target(name: "RouteSnappingCore"),
        .target(
            name: "MapsIndoorsRouteSnapping",
            dependencies: [
                "RouteSnappingCore",
                .product(name: "MapsIndoorsCore", package: "mapsindoors-core-ios"),
            ]
        ),
        .testTarget(
            name: "RouteSnappingCoreTests",
            dependencies: ["RouteSnappingCore"],
            resources: [.copy("Traces")]
        ),
        .testTarget(
            name: "MapsIndoorsRouteSnappingTests",
            dependencies: [
                "MapsIndoorsRouteSnapping",
                .product(name: "MapsIndoorsCore", package: "mapsindoors-core-ios"),
            ]
        ),
    ]
)
