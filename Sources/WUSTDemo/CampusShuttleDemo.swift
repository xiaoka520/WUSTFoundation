import Foundation
import WUSTFoundation

enum CampusShuttleDemo {
    static func run(using client: WUSTLoginClient) async throws {
        log("正在读取门户校车时刻表……")
        let schedule = try await client.fetchCampusShuttleSchedule()
        log("\(schedule.title)（\(schedule.departures.count) 班）")

        var previousHeading: String?
        for departure in schedule.departures {
            let heading = "\(departure.operatingDays) · \(departure.origin) → \(departure.destination)"
            if heading != previousHeading {
                log("\n\(heading)")
                previousHeading = heading
            }
            log("  \(departure.departureTime)  \(departure.route)")
        }
        for note in schedule.notes {
            log("\n\(note)")
        }
    }

    static func errorMessage(for error: CampusShuttleError) -> String {
        return error.localizedDescription
    }

    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
}
