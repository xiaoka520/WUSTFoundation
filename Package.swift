// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "WUSTFoundation",
    platforms: [
        .iOS(.v15),
        .macOS(.v15),
        .visionOS(.v1),
        .watchOS(.v11),
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "WUSTFoundation",
            targets: ["WUSTFoundation"]
        ),
        .executable(name: "WUSTDemo", targets: ["WUSTDemo"]),
        .executable(name: "WUSTLaundryDemo", targets: ["WUSTLaundryDemo"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/scinfu/SwiftSoup.git",
            from: "2.14.3"
        )
    ],
    targets: [
        .target(
            name: "WUSTCardResources", resources: [.copy("CampusCardCaptcha.mlmodelc")]
        ),
        .target(
            name: "WUSTCaptchaResources",
            resources: [.copy("EducgCaptcha.mlpackage"), .copy("CampusCardCaptcha.mlpackage")]
        ),
        .target(
            name: "WUSTFoundation",
            dependencies: [
                .target(name: "WUSTCardResources", condition: .when(platforms: [.watchOS])),
                .target(name: "WUSTCaptchaResources", condition: .when(platforms: [.iOS, .macOS, .visionOS])),
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency")
            ],
        ),
        .testTarget(
            name: "WUSTFoundationTests",
            dependencies: ["WUSTFoundation"],
            resources: [.copy("Fixtures/EducgCaptcha"), .copy("Fixtures/PTACaptcha"), .copy("Fixtures/CampusCardCaptcha"), .copy("Fixtures/UtilityCaptcha")],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency")
            ],
        ),
        .executableTarget(
            name: "WUSTLaundryDemo",
            dependencies: ["WUSTFoundation"]
        ),
        .executableTarget(
            name: "WUSTDemo",
            dependencies: [
                "WUSTFoundation",
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ],
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        ),
        .testTarget(name: "WUSTDemoTests", dependencies: ["WUSTDemo", "WUSTFoundation"]),
    ]
)
