import Foundation

/// A notice left by someone who found the signed-in user's card.
public struct CampusCardRecoveryNotice: Decodable, Sendable, Equatable {
    /// 服务记录的发布时间。
    public let publishTime: String
    /// 服务返回的位置地址。
    public let address: String
    /// 本条记录中的联系人姓名。
    public let contactName: String
    /// 当前流程使用的联系电话。
    public let phone: String

    private enum CodingKeys: String, CodingKey {
        case publishTime, address
        case contactName = "contactUsername"
        case phone = "tel"
    }
}

/// A registration submitted by the signed-in user for someone else's card.
public struct CampusCardPickupRecord: Decodable, Sendable, Equatable {
    /// 服务记录的发布时间。
    public let publishTime: String
    /// 记录所属用户姓名。
    public let ownerName: String
    /// 记录所属用户的标识。
    public let ownerID: String

    private enum CodingKeys: String, CodingKey {
        case publishTime
        case ownerName = "username"
        case ownerID = "idSerial"
    }

    /// 解码一卡通失物招领记录，保留原始业务字段。
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        publishTime = try fields.decode(String.self, forKey: .publishTime)
        ownerName = try fields.decode(String.self, forKey: .ownerName)
        guard let id = try fields.decode(CampusCardScalar.self, forKey: .ownerID).text, !id.isEmpty else {
            throw WUSTOperation.pickupRecords.issue(.format, "ownerID")
        }
        ownerID = id
    }
}

extension CampusCardClient {
    /// Uses only the current session's student or staff ID. Does not report a card lost.
    public func lostCardNotices() async throws -> [CampusCardRecoveryNotice] {
        do { return try await lostCardNoticesCore() }
        catch { throw WUSTOperation.cardQuery.outward(error) }
    }

    func lostCardNoticesCore() async throws -> [CampusCardRecoveryNotice] {
        struct Profile: Decodable {
            struct User: Decodable { let idSerial: CampusCardScalar }
            let user: User
        }
        let profile: Profile = try await post("user/info")
        guard let id = profile.user.idSerial.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty else { throw WUSTOperation.pickupRecords.issue(.format, "id") }
        let notices: [CampusCardRecoveryNotice]? = try await post("card/lossList", ["idSerial": id])
        return notices ?? []
    }

    /// Publishes pickup contact details to the card owner. Submit once after confirmation.
    public func registerFoundCard(
        ownerName: String, ownerID: String, address: String, phone: String
    ) async throws {
        do { return try await registerFoundCardCore(ownerName: ownerName, ownerID: ownerID, address: address, phone: phone) }
        catch { throw WUSTOperation.cardChange.outward(error) }
    }

    func registerFoundCardCore(
        ownerName: String, ownerID: String, address: String, phone: String
    ) async throws {
        func field(_ value: String, maxLength: Int) throws -> String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf16.count <= maxLength else {
                throw CampusCardError.invalidFoundCardRegistration
            }
            return text
        }
        let body = try [
            "username": field(ownerName, maxLength: 30),
            "idSerial": field(ownerID, maxLength: 30),
            "address": field(address, maxLength: 40),
            "tel": field(phone, maxLength: 11)
        ]
        try Task.checkCancellation()
        try await postForStatus("card/pickup", body)
    }
}
