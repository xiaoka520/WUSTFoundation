public struct AcademicTerm: Codable, Hashable, Sendable {
    public let id: String
    public let name: String


    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct AcademicTermList: Codable, Hashable, Sendable {
    public let terms: [AcademicTerm]
    public let selectedTermID: String?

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
