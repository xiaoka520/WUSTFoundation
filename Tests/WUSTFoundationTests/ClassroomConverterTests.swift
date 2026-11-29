import Testing
@testable import WUSTFoundation

struct ClassroomConverterTests {
    @Test(arguments: [
        ("12206", "教一楼二区206"),
        ("11C107", "教十一楼C区107"),
        ("13506", "教一楼三区506"),
        ("11B203(黄家湖)", "教十一楼B区203(黄家湖)"),
        ("21101（黄家湖）", "教二楼一区101（黄家湖）"),
        ("20A001", "教二十楼A区001")
    ])
    func convertsBothDirections(_ code: String, _ name: String) {
        #expect(ClassroomConverter.name(fromCode: code) == name)
        #expect(ClassroomConverter.code(fromName: name) == code)
    }

    @Test func acceptsArabicBuildingNamesAndNormalizesLetterCase() {
        #expect(ClassroomConverter.code(fromName: "教11楼c区107") == "11C107")
        #expect(ClassroomConverter.name(fromCode: " 11c107 ") == "教十一楼C区107")
    }

    @Test(arguments: ["", "在线课程虚拟教室", "黄家湖南区运动场", "教三楼107(黄家湖)", "教零楼一区101", "教一楼十区101", "教一楼一区10", "11C107extra"])
    func unknownLocationsAreNotGuessed(_ input: String) {
        #expect(ClassroomConverter.name(fromCode: input) == nil)
        #expect(ClassroomConverter.code(fromName: input) == nil)
    }
}
