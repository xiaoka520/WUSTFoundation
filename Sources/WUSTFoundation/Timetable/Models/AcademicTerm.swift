/// 由教务学期标识和展示名称组成的查询选项。
public struct AcademicTerm: Codable, Hashable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 供界面展示的名称。
    public let name: String


    /// 原样保留教务学期标识和展示名称。
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// 可查询学期及页面当前选中的学期标识。
public struct AcademicTermList: Codable, Hashable, Sendable {
    /// 当前页面可选的学期。
    public let terms: [AcademicTerm]
    /// 页面当前选中的学期标识。
    public let selectedTermID: String?

    /// 保留学期选项顺序及页面选中的学期标识。
    public init(terms: [AcademicTerm], selectedTermID: String? = nil) {
        self.terms = terms
        self.selectedTermID = selectedTermID
    }
}

struct AdmissionTermFilter {
    private let admissionYear: Int?

    init(studentID: String?) {
        if let studentID, studentID.count >= 4,
           let year = Int(studentID.prefix(4)), year >= 1000 {
            admissionYear = year
        } else {
            admissionYear = nil
        }
    }

    func includes(_ id: String) -> Bool {
        guard let admissionYear, let firstYear = id.split(separator: "-").first,
              firstYear.count == 4, let year = Int(firstYear) else { return true }
        return year >= admissionYear
    }
}
