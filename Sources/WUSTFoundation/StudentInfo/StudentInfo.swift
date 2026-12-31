import Foundation

/// 学籍卡上的个人资料，展示和缓存时应限定到当前账号。
public struct StudentInfo: Sendable {
    /// 学籍登记的姓名。
    public let name: String
    /// 校园账号对应的学号，禁止写入日志。
    public let studentID: String
    /// 学生所在院系。
    public let college: String
    /// 学籍登记的专业。
    public let major: String
    /// 学籍登记的班级。
    public let className: String
    /// 学籍中的出生日期原文。
    public let birthday: String
    /// 学籍登记的性别。
    public let sex: String
    /// 学籍登记的民族。
    public let nationality: String
    /// 学籍登记的籍贯。
    public let hometown: String
    /// 学籍登记的证件号码，禁止写入日志。
    public let idNumber: String
    /// 用户头像的原始图像字节。
    public internal(set) var avatarData: Data?
    
    /// 保存同一学籍卡中的身份、院系、专业和班级等资料。
    public init(
        name: String,
        studentID: String,
        college: String,
        major: String,
        className: String,
        birthday: String,
        sex: String,
        nationality: String,
        hometown: String,
        idNumber: String,
        avatarData: Data? = nil
    ) {
        self.name = name
        self.studentID = studentID
        self.college = college
        self.major = major
        self.className = className
        self.birthday = birthday
        self.sex = sex
        self.nationality = nationality
        self.hometown = hometown
        self.idNumber = idNumber
        self.avatarData = avatarData
    }
    
}
