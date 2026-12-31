/// Only active calls are retained. No result or credential is cached after completion.
actor DeviceMutations {
    enum Resource: Hashable, Sendable { case device(String), order(String), sku(String) }
    private enum Account: Hashable { case smart(String), laundry(String), utility(String) }
    private struct Key: Hashable { let account: Account; let resource: Resource }
    static let shared = DeviceMutations()
    private var active = Set<Key>()

    func performUtilityStart<T: Sendable>(_ device: UtilityDevice, token: String,
                                           _ operation: @Sendable () async throws -> T) async throws -> T {
        try await perform(Key(account: .utility(token), resource: .device(device.id)), operation)
    }

    func performSmart<T: Sendable>(_ resource: Resource, token: String,
                              _ operation: @Sendable () async throws -> T) async throws -> T {
        try await perform(Key(account: .smart(token), resource: resource), operation)
    }

    func perform<T: Sendable>(_ resource: Resource, for credential: LaundryCredential,
                              _ operation: @Sendable () async throws -> T) async throws -> T {
        try await perform(Key(account: .laundry(credential.userID), resource: resource), operation)
    }

    private func perform<T: Sendable>(_ key: Key, _ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard active.insert(key).inserted else { throw WUSTFailureReason.business(.busy) }
        defer { active.remove(key) }
        return try await operation()
    }
}

/// 仅描述最近一次查询结果。设备状态不代表订单、付款或启动已获确认。
public enum WUSTDeviceAvailability: Equatable, Sendable {
    /// 设备空闲。
    case idle
    /// 设备正在被占用。
    case occupied
    /// 设备离线。
    case offline
    /// 设备故障。
    case faulty
    /// 设备已停止或停用。
    case stopped
    /// 当前状态无法确定。
    case unknown

    /// 仅接受明确的不可用原因，不根据模糊关键字或未确认的数值推测设备状态。
    static func washer(reason: String?, hasOrder: Bool, enabled: Bool) -> Self {
        switch reason?.filter({ !$0.isWhitespace }) ?? "" {
        case "设备离线", "设备已离线", "离线": return .offline
        case "设备故障", "故障": return .faulty
        case "设备占用", "设备使用中", "使用中", "占用": return .occupied
        case "设备停用", "停用": return .stopped
        case "": return hasOrder ? .occupied : (enabled ? .idle : .unknown)
        // A nonempty restriction takes precedence over the permission flag.
        default: return hasOrder ? .occupied : .unknown
        }
    }
}

extension LaundryWasher {
    /// 平台的停用码不区分故障和离线，保留停用语义及原始 workStatus。
    public var availability: WUSTDeviceAvailability {
        switch state {
        case .idle: .idle
        case .running: .occupied
        case .stopped: .stopped
        case .unknown: .unknown
        }
    }
}

extension UtilityClient.Device {
    /// 只将平台明确的空闲状态用于启动判断。
    public var availability: WUSTDeviceAvailability {
        switch statusCode {
        case 0: .idle
        case 1: .occupied
        default: .unknown
        }
    }
}

extension SmartLaundryWasher {
    /// 根据扫码响应的不可用原因、在途订单及下单许可区分设备状态。
    public var availability: WUSTDeviceAvailability {
        .washer(reason: reason, hasOrder: existingOrderID != nil, enabled: canOrder)
    }
}
