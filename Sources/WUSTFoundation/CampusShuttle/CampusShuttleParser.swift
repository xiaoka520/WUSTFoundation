import Foundation
import SwiftSoup

struct CampusShuttleParser {
    func parse(_ html: String) throws -> CampusShuttleSchedule {
        let document = try SwiftSoup.parseBodyFragment(html)
        guard let body = document.body() else { throw CampusShuttleError.invalidSchedule }
        let headers = ["日期", "起点", "终点", "发车时间", "行车线路"]
        let aliases = ["始发站": "起点", "终点站": "终点", "行车路线": "行车线路"]
        var selected: (Element, HTMLTableGrid, Int, [Int])?
        for candidate in try body.select("table") {
            guard try candidate.select("tr").size() > 0 else { continue }
            do {
                let grid = try HTMLTableGrid(candidate)
                guard let header = try grid.header(headers, aliases: aliases) else { continue }
                guard selected == nil else { throw CampusShuttleError.invalidSchedule }
                selected = (candidate, grid, header.row, header.columns)
            } catch is HTMLTableGrid.Failure { throw CampusShuttleError.invalidSchedule }
        }
        guard let (table, grid, headerRow, columns) = selected else { throw CampusShuttleError.invalidSchedule }
        let caption = try table.children().array().first { $0.tagName() == "caption" }?.text()
        let fullWidth = grid.cells.filter { $0.columnSpan == grid.columnCount }
        let title = try fullWidth.first { $0.row < headerRow }?.element.text() ?? caption ?? "校车时刻表"
        var departures: [CampusShuttleDeparture] = []
        var notes = try fullWidth.filter { $0.row > headerRow }.map { try $0.element.text() }.filter { !$0.isEmpty }
        let records: [[HTMLTableGrid.Cell]]
        do { records = try grid.records(after: headerRow, columns: columns, ignoringFullWidthNotes: true) }
        catch { throw CampusShuttleError.invalidSchedule }
        for record in records {
            let values = try record.map { try $0.element.text().trimmingCharacters(in: .whitespacesAndNewlines) }
            if values.allSatisfy({ $0.isEmpty }) { continue }
            guard values.allSatisfy({ !$0.isEmpty }),
                  values[3].range(
                      of: #"\A(?:[01]?[0-9]|2[0-3])[:：][0-5][0-9]\z"#,
                      options: .regularExpression
                  ) != nil else {
                throw CampusShuttleError.invalidSchedule
            }
            departures.append(CampusShuttleDeparture(
                operatingDays: values[0], origin: values[1], destination: values[2],
                departureTime: values[3].replacingOccurrences(of: "：", with: ":"), route: values[4]
            ))
        }

        guard !departures.isEmpty else { throw CampusShuttleError.invalidSchedule }
        for candidate in try body.select("table").array().reversed() { try candidate.remove() }
        notes += try NoticeTextExtractor.paragraphs(from: body)
        return CampusShuttleSchedule(title: title, departures: departures, notes: notes)
    }
}
