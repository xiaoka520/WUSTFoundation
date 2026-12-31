import Foundation

/// 学期选择、课表结构或上课时间不符合预期。
public enum TimetableError: Error, Equatable, LocalizedError {
    /// 数字列表格式无效。
    case invalidNumberList
    /// 时间表达式无法识别。
    case invalidTimeFormat
    /// 缺少课程名称。
    case missingCourseName
    /// 缺少课程时间。
    case missingCourseTime
    /// 未找到约定的表格。
    case tableNotFound
    /// 无法可靠确定表格结构。
    case invalidTableStructure
    /// 地址不符合服务约定。
    case invalidURL
    /// 无法按表单要求编码。
    case invalidFormEncoding
    /// 未找到约定的表单。
    case formNotFound
    /// 无法识别当前表单结构。
    case unsupportedForm
    /// 课表页面超过大小限制。
    case responseTooLarge
    /// 服务返回未预期的 HTTP 状态码。
    case unexpectedStatusCode(Int)
    /// 无法按约定的字符集解码。
    case invalidEncoding
    /// 收到不符合当前流程的跳转。
    case unexpectedRedirect
    /// 需要恢复该服务的登录状态。
    case authenticationRequired
    /// 学期标识无效。
    case invalidTerm
    /// 服务返回的筛选条件与请求不一致。
    case selectionNotReflected
    /// 日期不存在或格式无效。
    case invalidDate
    /// 未找到当前教学周。
    case teachingWeekNotFound
    /// 教学周次无效。
    case invalidTeachingWeek

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .invalidNumberList:
            return "课表中的周次或节次超出解析范围，或数字列表格式无效。"
        case .invalidTimeFormat:
            return "课表包含尚未支持的时间格式，或课程块中存在多组时间。"
        case .missingCourseName:
            return "非空课程块缺少课程名称。"
        case .missingCourseTime:
            return "课程块缺少周次与节次。"
        case .tableNotFound:
            return "响应中没有找到课表，不能将其当作空课表。"
        case .invalidTableStructure:
            return "课表或学期选项的页面结构不符合预期。"
        case .invalidURL:
            return "课表请求地址无效。"
        case .invalidFormEncoding:
            return "课表查询表单编码失败。"
        case .formNotFound:
            return "响应中没有找到课表查询表单。"
        case .unsupportedForm:
            return "课表表单的提交方式、地址或必要字段不符合预期。"
        case .responseTooLarge: return "课表页面超过大小限制。"
        case .unexpectedStatusCode(let code):
            return "课表请求失败（HTTP \(code)）。"
        case .invalidEncoding:
            return "课表页面无法按 UTF-8 解码。"
        case .unexpectedRedirect:
            return "课表请求跳转到了非预期地址。"
        case .authenticationRequired:
            return "课表查询需要有效的教务会话。"
        case .invalidTerm:
            return "所选学期已不在服务器提供的选项中，请重新读取学期列表。"
        case .selectionNotReflected:
            return "服务器返回的学期、周次或模板与提交条件不一致，未返回这份课表。"
        case .invalidDate:
            return "日期无效，请使用真实存在的 yyyyMMdd 日期。"
        case .teachingWeekNotFound:
            return "服务器片段中没有可读取的教学周标签，暂不能校准。可能是学期外日期或页面格式变化。"
        case .invalidTeachingWeek:
            return "教学周或总周数无效、相互冲突，或查询周次超出已校准范围。"
        }
    }
}
