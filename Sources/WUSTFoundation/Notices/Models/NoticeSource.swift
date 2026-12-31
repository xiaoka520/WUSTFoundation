import Foundation

/// 通知所属栏目，用于确定列表入口及允许的页面范围。
public enum NoticeSource: String, CaseIterable, Codable, Hashable, Sendable {
    /// 校园通知。
    case campus
    /// 教务通知。
    case academicAffairs
    /// 学工通知。
    case studentAffairs
    /// 科研通知。
    case research
    /// 研究生院通知。
    case graduateSchool

    /// 供界面展示的名称。
    public var name: String {
        switch self {
        case .campus: return "校园通知"
        case .academicAffairs: return "教务通知"
        case .studentAffairs: return "学工通知"
        case .research: return "科研通知"
        case .graduateSchool: return "研究生院通知"
        }
    }

    /// 对应列表页的地址。
    public var listURL: URL {
        switch self {
        case .campus: return URL(string: "https://www.wust.edu.cn/index/tzgg.htm")!
        case .academicAffairs: return URL(string: "https://jwc.wust.edu.cn/tzgg.htm")!
        case .studentAffairs: return URL(string: "https://xgc.wust.edu.cn/tzgg.htm")!
        case .research: return URL(string: "https://kjc.wust.edu.cn/tzgg.htm")!
        case .graduateSchool: return URL(string: "https://ysxy.wust.edu.cn/tzgg.htm")!
        }
    }
}
