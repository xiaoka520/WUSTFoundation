/// 按学期和可选考试类别筛选考试安排。
public struct ExamQuery: Codable, Hashable, Sendable {
    /// 教务系统的学期标识。
    public let termID: String
    /// 筛选所用的类别标识。
    public let categoryID: String?

    /// 使用查询表单返回的学期标识和可选考试类别标识。
    public init(termID: String, categoryID: String? = nil) {
        self.termID = termID
        self.categoryID = categoryID
    }
}

/// 查询表单中用于提交的标识和供用户查看的名称。
public struct ExamOption: Codable, Hashable, Sendable {
    /// 当前资源在所属业务范围内的标识。
    public let id: String
    /// 供界面展示的名称。
    public let name: String

    /// 保存查询时提交的标识和供用户选择的名称。
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// 查询页允许选择的学期、考试类别和默认选项。
public struct ExamQueryOptions: Codable, Hashable, Sendable {
    /// 当前页面可选的学期。
    public let terms: [ExamOption]
    /// 本次查询可用的分类。
    public let categories: [ExamOption]
    /// 页面当前选中的学期标识。
    public let selectedTermID: String?
    /// 页面当前选中的类别标识。
    public let selectedCategoryID: String?

    /// 组合可用的学期、考试类别和当前页面选中项。
    public init(
        terms: [ExamOption],
        categories: [ExamOption],
        selectedTermID: String?,
        selectedCategoryID: String?
    ) {
        self.terms = terms
        self.categories = categories
        self.selectedTermID = selectedTermID
        self.selectedCategoryID = selectedCategoryID
    }
}
