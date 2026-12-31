import Foundation

/// 同一业务资源的原始标识符。不同资源类型无法互相替换。
/// 例如 `WUSTIdentifier<LaundryOrder>` 不能当作一卡通流水号使用。
public struct WUSTIdentifier<Resource>: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// 保留前导零和大小写。仅在调用原服务时使用，避免写入日志。
    public let rawValue: String

    /// 空白标识符无效。不会自动修剪或将数字字符串转换成整数。
    public init?(_ value: String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        rawValue = value
    }

    /// 日志只显示类型。
    public var description: String { "WUSTIdentifier(<redacted>)" }
    /// 调试输出同样隐藏原值。
    public var debugDescription: String { description }
}

/// 人民币金额。保留收支符号，元和分之间转换不经过二进制浮点数。
public struct WUSTMoney: Sendable, Hashable {
    /// 以元为单位的精确金额。
    public let yuan: Decimal

    /// 接受有限十进制金额，可保留不足一分的精度。
    public init?(yuan: Decimal) {
        guard yuan.isFinite else { return nil }
        self.yuan = yuan
    }

    /// 从整数分换算为元。
    public init(fen: Int) { yuan = Decimal(fen) / 100 }

    /// 无法精确表示为整数分或超出 Int 范围时返回 nil，绝不四舍五入。
    public var exactFen: Int? {
        guard yuan >= Decimal(Int.min) / 100, yuan <= Decimal(Int.max) / 100 else { return nil }
        return Int(NSDecimalNumber(decimal: yuan * 100).stringValue)
    }
}

extension CampusCardTransaction {
    /// 余额流水可能有流水号，普通消费记录可能没有。
    public var identifier: WUSTIdentifier<Self>? { transactionID.flatMap { WUSTIdentifier($0) } }
    /// 保留消费为负、收入为正的方向。
    public var money: WUSTMoney? { WUSTMoney(yuan: amount) }
    /// 按学校日历解释交易日。无法解析时保留原始 date 供调用方核对。
    public var transactionDay: AcademicDate? { AcademicDate(serviceDay: date) }
}

extension SmartLaundryBill {
    /// 账单所属订单的原始标识符。
    public var identifier: WUSTIdentifier<Self>? { WUSTIdentifier(orderID) }
    /// 按接口的整数分换算账单金额。
    public var money: WUSTMoney { WUSTMoney(fen: amountFen) }
}

extension SmartLaundryProgram {
    /// 设备程序标价，实际支付金额以账单为准。
    public var money: WUSTMoney { WUSTMoney(fen: priceFen) }
}

/// 带有服务端字符串标识的查询记录。标识类型随记录类型区分。
public protocol WUSTIdentifiedResource: Identifiable, Sendable where ID == String {}

extension WUSTIdentifiedResource {
    /// 保留原始值与前导零。标识缺失时不能用于后续查询。
    public var identifier: WUSTIdentifier<Self>? { WUSTIdentifier(id) }
}

extension LaundryOrder: WUSTIdentifiedResource {}
extension LaundryShop: WUSTIdentifiedResource {}
extension LaundryWasher: WUSTIdentifiedResource {}
extension LaundryDeviceMode: WUSTIdentifiedResource {}
extension SmartLaundryStore: WUSTIdentifiedResource {}
extension SmartLaundryOrder: WUSTIdentifiedResource {}
extension PTATask: WUSTIdentifiedResource {}
extension EducgTask: WUSTIdentifiedResource {}
extension ZhihuishuCourseTask: WUSTIdentifiedResource {}
extension WeLearnPendingTask: WUSTIdentifiedResource {}

extension LaundryDeviceMode {
    /// 设备程序的原始十进制标价。计费单位沿用服务返回的 unit。
    public var decimalPrice: Decimal? { JSONScalar.decimal(price) }
    /// 普通优惠价格，缺失时不擅自改用标价。
    public var decimalDiscountPrice: Decimal? { discountPrice.flatMap(JSONScalar.decimal) }
    /// 会员优惠价格。读取此值不表示当前账号享有该优惠。
    public var decimalVIPDiscountPrice: Decimal? { vipDiscountPrice.flatMap(JSONScalar.decimal) }
}

extension LibraryBooklist {
    /// 书单无有效标识符时不可继续查询书目。
    public var identifier: WUSTIdentifier<Self>? { id.flatMap { WUSTIdentifier($0) } }
}

extension NoticeSummary {
    /// 通知列表中的发布日期，按学校日历比较日期。
    public var publicationDay: AcademicDate? { AcademicDate(serviceDay: publishedDate) }
}

extension AcademicDate {
    /// 上海校历自然日的 yyyy-MM-dd 表示，可作为日期筛选参数。
    public var serviceDay: String { String(format: "%04d-%02d-%02d", year, month, day) }


    /// 将服务返回的 yyyy-MM-dd 或 yyyyMMdd 转换成无时间分量的校园日期。
    /// 不会从一段文字中猜测日期，也不会将无效月份或日期进位。
    public init?(serviceDay: String) {
        if serviceDay.utf8.count == 8 {
            guard let date = try? AcademicDate(yyyyMMdd: serviceDay) else { return nil }
            self = date
        } else {
            guard let value = NoticeDate.parseExact(serviceDay),
                  let date = try? AcademicDate(year: value.year, month: value.month, day: value.day) else { return nil }
            self = date
        }
    }
}

extension LaundryScannedDevice: WUSTIdentifiedResource {}
extension LaundryDeviceDetails: WUSTIdentifiedResource {}
extension PTATask.Group: WUSTIdentifiedResource {}
extension UtilityDevice: WUSTIdentifiedResource {}
extension AcademicTerm: WUSTIdentifiedResource {}
extension GradeOption: WUSTIdentifiedResource {}
extension ExamOption: WUSTIdentifiedResource {}
extension SecondClassCreditCategory: WUSTIdentifiedResource {}

extension LaundryPaymentBinding {
    /// 支付结果未知时，用这个标识查询原订单。支付流水号不能用于查单。
    public var orderIdentifier: WUSTIdentifier<LaundryOrder>? { WUSTIdentifier(orderID) }
}

extension SmartLaundryBill {
    /// 对应的洗衣订单。账单标识与订单标识具有不同的资源类型。
    public var orderIdentifier: WUSTIdentifier<SmartLaundryOrder>? { WUSTIdentifier(orderID) }
}

extension CampusCardBalanceAccount {
    /// 当前筛选账户的人民币余额，未返回余额时为 nil。
    public var balanceMoney: WUSTMoney? { balance.flatMap(WUSTMoney.init(yuan:)) }
}

extension CampusCardTransaction {
    /// 该笔交易发生后的账户余额，仅在流水包含余额时可用。
    public var balanceMoney: WUSTMoney? { balance.flatMap(WUSTMoney.init(yuan:)) }
}

extension CampusElectricityReading {
    /// 服务实际返回的电费余额。缺失时不会混入估算值。
    public var balanceMoney: WUSTMoney? { balance.flatMap(WUSTMoney.init(yuan:)) }
    /// 电表页中独立的一卡通人民币余额。
    public var cardBalanceMoney: WUSTMoney? { cardBalance.flatMap(WUSTMoney.init(yuan:)) }
    /// 仅在服务没有提供电费余额时，根据余量和单价估算。展示时需标明来源。
    public var estimatedBalanceMoney: WUSTMoney? { estimatedBalance.flatMap(WUSTMoney.init(yuan:)) }
}

extension LibraryLoan {
    /// 无时间分量的借出日。未提供或格式不明确时保留原始 loanDate。
    public var loanDay: AcademicDate? { loanDate.flatMap(AcademicDate.init(serviceDay:)) }
    /// 无时间分量的应还日。未提供或格式不明确时保留原始 dueDate。
    public var dueDay: AcademicDate? { dueDate.flatMap(AcademicDate.init(serviceDay:)) }
}


extension CampusCardPaymentLimits {
    /// 单次交易限额。保留服务端十进制元精度。
    public var perTransactionMoney: WUSTMoney? { WUSTMoney(yuan: perTransaction) }
    /// 同一自然日累计限额。缺失的支付配置不能作为零限额。
    public var dailyMoney: WUSTMoney? { WUSTMoney(yuan: daily) }
}
