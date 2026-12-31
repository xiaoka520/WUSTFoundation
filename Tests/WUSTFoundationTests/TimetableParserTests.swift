import Testing
@testable import WUSTFoundation

@Suite
struct TimetableParserTests {
    @Test func internshipKeepsCampusParityAndNoncontiguousPeriods() throws {
        let block = TimetableHTML.course(name: "毕业实习", time: "1-6、9（单周）[1-3-5节]", location: "跨校区 校外实践基地 A区")
        let result = try TimetableHTML.parse([block, "", "", "", "", "", ""])
        let meeting = try #require(result.meetings.first)
        #expect(meeting.weeks == [1, 3, 5, 9])
        #expect(meeting.sections == [1, 3, 5])
        #expect(meeting.location == "跨校区 校外实践基地 A区")
    }

    @Test func emptyCellsPreserveSundayPositionAndExcludeSimplifiedCopies() throws {
        var cells = Array(repeating: "", count: 7)
        cells[6] = TimetableHTML.course(time: "1-15(周)[12节]")
        let timetable = try TimetableHTML.parse(cells)
        let meeting = try #require(timetable.meetings.first)
        #expect(timetable.meetings.count == 1)
        #expect(meeting.weekday == .sunday)
        #expect(meeting.sections == [12])
        #expect(meeting.weeks == Array(1...15))
    }

    @Test func sameCellCoursesKeepDifferentLocationsAndRemoveOnlyExactDuplicates() throws {
        let first = TimetableHTML.course(location: "示例教室 A")
        let second = TimetableHTML.course(location: "示例教室 B")
        let content = [first, first, second].joined(separator: "<br>---------------------<br>")
        let timetable = try TimetableHTML.parse([content, "", "", "", "", "", ""])
        #expect(timetable.meetings.count == 2)
        #expect(Set(timetable.meetings.compactMap(\.location)) == ["示例教室 A", "示例教室 B"])
        #expect(timetable.meetings.allSatisfy { $0.weeks == [1, 2, 4] && $0.sections == [1, 2] })
    }

    @Test func missingOptionalFieldsRemainNil() throws {
        let timetable = try TimetableHTML.parse([TimetableHTML.course(location: nil), "", "", "", "", "", ""])
        let meeting = try #require(timetable.meetings.first)
        #expect(meeting.teacher == nil)
        #expect(meeting.teachingClass == nil)
        #expect(meeting.location == nil)
        #expect(meeting.courseID == nil)
    }

    @Test func filtersPreserveGapsAndOriginalWeekList() throws {
        let timetable = try TimetableHTML.parse([TimetableHTML.course(), "", "", "", "", "", ""])
        #expect(timetable.meetings(inWeek: 3).isEmpty)
        #expect(timetable.meetings(inWeek: 2, on: .sunday).isEmpty)
        #expect(timetable.meetings(inWeek: 2, on: .monday).first?.weeks == [1, 2, 4])
    }

    @Test func validEmptyGridIsDifferentFromMissingTable() throws {
        #expect(try TimetableHTML.parse(Array(repeating: "&nbsp;<br>", count: 7)).meetings.isEmpty)
        #expect {
            try TimetableParser().parse(from: "<html></html>", term: TimetableHTML.term, maxWeek: 30, maxSection: 12)
        } throws: { ($0 as? WUSTFailure)?.code == .missing }
    }

    @Test func duplicateWeekdayAndMissingCellAreRejected() {
        let cells = Array(repeating: "", count: 7)
        var weekdays = TimetableHTML.weekdays
        weekdays[0] = "周日"
        #expect {
            try TimetableParser().parse(
                from: TimetableHTML.page(cells: cells, weekdays: weekdays),
                term: TimetableHTML.term, maxWeek: 30, maxSection: 12
            )
        } throws: { ($0 as? WUSTFailure)?.code == .format }
        #expect {
            try TimetableHTML.parse(Array(repeating: "", count: 6))
        } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    @Test func nonemptyBrokenCourseIsNotSilentlyDiscarded() {
        #expect {
            try TimetableHTML.parse(["示例课程但没有时间", "", "", "", "", "", ""])
        } throws: { ($0 as? WUSTFailure)?.code == .missing }
        #expect {
            try TimetableHTML.parse([TimetableHTML.course(name: ""), "", "", "", "", "", ""])
        } throws: { ($0 as? WUSTFailure)?.code == .missing }
        #expect {
            let course = TimetableHTML.course() + "<font title='周次(节次)'>5(周)[03节]</font>"
            return try TimetableHTML.parse([course, "", "", "", "", "", ""])
        } throws: { ($0 as? WUSTFailure)?.code == .format }
    }

    @Test func termIDsAndDisplayNamesRemainSeparateFields() throws {
        let html = "<select id='xnxq01id'><option value='sample-next'>示例下学期</option><option value='sample-current' selected>示例本学期</option></select>"
        let result = try TimetableParser().parseAcademicTerms(from: html)
        #expect(result.terms.count == 2)
        #expect(result.selectedTermID == "sample-current")
        #expect(result.terms[1].name == "示例本学期")
    }

    @Test func termWithoutExplicitSelectionRemainsUnknown() throws {
        let result = try TimetableParser().parseAcademicTerms(
            from: "<select id='xnxq01id'><option value='sample'>示例学期</option></select>"
        )
        #expect(result.selectedTermID == nil)
    }

    @Test(arguments: ["", "1,,2", "3-1", "1-", "1-3-5", "0", "-1", "31", "1-31", "1.5"])
    func malformedNumberListsThrow(_ text: String) {
        #expect(throws: TimetableError.invalidNumberList) {
            try TimetableTimeParser().parseNumberList(from: text, upperBound: 30)
        }
    }

    @Test func disjointWeeksAndSectionsAreNotExpandedAcrossGaps() throws {
        let time = try TimetableTimeParser().parse(from: "1-2,4,4(周)[01,03-04节]", maxWeek: 30, maxSection: 12)
        #expect(time.weeks == [1, 2, 4])
        #expect(time.sections == [1, 3, 4])
    }

    @Test func enumeratedSectionsPreserveGapsAndDeduplicateRows() throws {
        let course = TimetableHTML.course(time: "1-12(周)[05-06-07-08节]")
        let row = TimetableHTML.page(cells: ["", "", "", "", "", course, ""])
        let html = row.replacingOccurrences(of: "<tr><th>备注", with:
            "<tr><th>第四大节</th>" + String(repeating: "<td><div class='kbcontent'></div></td>", count: 5)
            + "<td><div class='kbcontent'>\(course)</div></td><td><div class='kbcontent'></div></td></tr><tr><th>备注")
        let table = try TimetableParser().parse(from: html, term: TimetableHTML.term, maxWeek: 30, maxSection: 12)
        #expect(table.meetings.count == 1)
        #expect(table.meetings.first?.sections == [5, 6, 7, 8])
        let parser = TimetableTimeParser()
        for list in ["01-12", "01-02-03-04-05-06-07-08-09-10-11-12"] {
            let time = try parser.parse(from: "1(周)[\(list)节]", maxWeek: 30, maxSection: 12)
            #expect(time.sections == Array(1...12))
        }
        let gaps = try parser.parse(from: "1(周)[01-02-02-05-06,06-07节]", maxWeek: 30, maxSection: 12)
        #expect(gaps.sections == [1, 2, 5, 6, 7])
    }

    @Test func localizedTimeAndWeekParity() throws {
        let odd = TimetableHTML.course(time: "１－６，９（单周） ［０１、０３－０４节］")
        let even = TimetableHTML.course(time: "1–5,8~10(双周)[03—04节]")
        let table = try TimetableHTML.parse([odd, even, "", "", "", "", ""])
        #expect(table.meetings.count == 2)
        let monday = try #require(table.meetings.first { $0.weekday == .monday })
        #expect(monday.weeks == [1, 3, 5, 9])
        #expect(monday.sections == [1, 3, 4])
        #expect(table.meetings.first { $0.weekday == .tuesday }?.weeks == [2, 4, 8, 10])
    }

    @Test func timeFailureDiagnostics() async {
        let cases: [(String, TimetableTimeDiagnostic.Field, TimetableTimeDiagnostic.Reason)] = [
            ("1，,3(周)[01节]", .weeks, .emptySegment),
            ("1-31(周)[01节]", .weeks, .outOfBounds),
            ("2(单周)[01节]", .weeks, .emptyParity),
            ("1(周)[12-13节]", .sections, .outOfBounds),
            ("1(周)[03-01节]", .sections, .invalidRange),
            ("1(周)[01-03-02节]", .sections, .invalidRange),
            ("1(周)[01-02-13节]", .sections, .outOfBounds),
            ("1(周)[01--03节]", .sections, .invalidNumber),
            ("1(周)[private-text-value-here节]", .sections, .invalidNumber),
            ("1(周)[private节]", .sections, .invalidNumber)
        ]
        for (text, field, reason) in cases {
            await confirmation("One structural diagnostic") { received in
                TimetableTimeDiagnostic.$report.withValue({ actualField, actualReason in
                    #expect(actualField == field)
                    #expect(actualReason == reason)
                    received()
                }) {
                    #expect(throws: TimetableError.invalidNumberList) {
                        try TimetableTimeParser().parse(from: text, maxWeek: 30, maxSection: 12)
                    }
                }
            }
        }
    }

    @Test(arguments: ["1-2周[01-02节]", "1-2(周)[01-02节", "1-9(未知周)[01-02节]"])
    func unsupportedTimeFormatsThrow(_ text: String) {
        #expect(throws: TimetableError.invalidTimeFormat) {
            try TimetableTimeParser().parse(from: text, maxWeek: 30, maxSection: 12)
        }
    }
}

extension TimetableParserTests {
    @Test func mapsReorderedWeekdaysAndChecksTerm() throws {
        let course = TimetableHTML.course(name: "示例", time: "1-6(周)[1-2节]", location: "A")
        let html = TimetableHTML.page(cells: [course] + Array(repeating: "", count: 6),
            weekdays: ["周　日"] + Array(TimetableHTML.weekdays.dropLast()))
            .replacingOccurrences(of: "<th></th>", with: "<th></th><th>备注</th>")
            .replacingOccurrences(of: "第一大节</th>", with: "第一大节</th><td>备注</td>")
        func parse(_ page: String) throws -> Timetable {
            try TimetableParser().parseCore(from: page, term: TimetableHTML.term, maxWeek: 30, maxSection: 12)
        }
        #expect(try parse(html).meetings.first?.weekday == .sunday)
        for bad in [html + html, html + "<a rel=next>更多</a>",
                    "<select id=xnxq01id><option selected value=wrong>其他</option></select>" + html] {
            #expect(throws: TimetableError.self) { try parse(bad) }
        }
    }
}
