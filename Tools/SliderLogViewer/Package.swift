// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "SliderLogViewer", platforms: [.macOS(.v15)],
    products: [.executable(name: "SliderLogViewer", targets: ["SliderLogViewer"])],
    targets: [.executableTarget(name: "SliderLogViewer"),
              .testTarget(name: "SliderLogViewerTests", dependencies: ["SliderLogViewer"])]
)
