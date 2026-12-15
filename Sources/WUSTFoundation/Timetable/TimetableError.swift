import Foundation

public enum TimetableError: Error, Equatable, LocalizedError {
    case invalidNumberList
    case invalidTimeFormat
    case missingCourseName
    case missingCourseTime
    case tableNotFound
    case invalidTableStructure
    case invalidURL
    case invalidFormEncoding
    case formNotFound
    case unsupportedForm
    case invalidResponse
    case responseTooLarge
    case unexpectedStatusCode(Int)
    case invalidEncoding
    case unexpectedRedirect
    case authenticationRequired
    case invalidTerm
    case selectionNotReflected
    case invalidDate
    case teachingWeekNotFound
    case invalidTeachingWeek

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
        case .invalidResponse:
            return "课表服务器返回了无效响应。"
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
