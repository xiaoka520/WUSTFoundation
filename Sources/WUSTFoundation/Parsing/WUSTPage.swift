import Foundation

/// 分页查询的下一步。只沿服务确认的页码或链接继续查询。
public enum WUSTPageContinuation: Sendable, Equatable {
    /// 按指定页码继续查询，首页为 1。
    case page(Int)
    /// 使用服务确认的下一页链接。
    case url(URL)
    /// 已确认没有下一页。
    case end
    /// 服务没有提供足以确定下一页的信息。
    case unknown
    /// 本页仍可使用。继续加载失败时保留具体原因。
    case failed(WUSTFailure)
}

/// 统一读取各类查询结果。保留各服务原始分页字段供业务使用。
public protocol WUSTPage: Sendable {
    /// 本页对应的查询游标。外部实现无法提供时可使用默认 nil。
    var position: WUSTPageContinuation? { get }
    /// 单页中的记录类型。
    associatedtype Item: Sendable
    /// 本页按服务顺序返回的记录。
    var items: [Item] { get }
    /// 继续读取的依据，只有 end 确认列表已结束。
    var next: WUSTPageContinuation { get }
}

extension WUSTPage {
    /// 未声明当前位置的外部分页结果不参与游标匹配。
    public var position: WUSTPageContinuation? { nil }
}

struct PageBounds {
    let pages: Int
    let expected: Int
    let next: Int?

    init?(page: Int, size: Int, total: Int) {
        guard page > 0, size > 0, total >= 0 else { return nil }
        let full = total / size, rest = total % size
        pages = full + (rest == 0 ? 0 : 1)
        expected = page <= full ? size : (page == pages ? rest : 0)
        next = page < pages ? page + 1 : nil
    }
}

extension LibraryPage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .page(currentPage) }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation {
        guard currentPage > 0, totalPages >= 0 else { return .unknown }
        return currentPage < totalPages ? .page(currentPage + 1) : .end
    }
}

extension CampusCardTransactionPage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .page(page) }
    /// 当前页按服务顺序返回的记录。
    public var items: [CampusCardTransaction] { records }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation { hasMore ? .page(page + 1) : .end }
}

extension NoticePage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .url(url) }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation {
        if let nextPageURL { return .url(nextPageURL) }
        guard let currentPage, let totalPages, currentPage >= totalPages else { return .unknown }
        return .end
    }
}

extension LaundryOrderPage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .page(currentPage) }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation { nextPage.map(WUSTPageContinuation.page) ?? .end }
}

extension LaundryWasherPage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .page(currentPage) }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation { nextPage.map(WUSTPageContinuation.page) ?? .end }
}

extension LaundryShopPage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { currentPage.map(WUSTPageContinuation.page) }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation {
        guard let currentPage else { return total == items.count ? .end : .unknown }
        return PageBounds(page: currentPage, size: 10, total: total)?.next.map(WUSTPageContinuation.page) ?? .end
    }
}

extension SmartLaundryStorePage: WUSTPage {
    /// 当前页对应的页码或链接。
    public var position: WUSTPageContinuation? { .page(page) }
    /// 当前页按服务顺序返回的记录。
    public var items: [SmartLaundryStore] { stores }
    /// 服务确认的后续分页状态，无法确定时为 unknown。
    public var next: WUSTPageContinuation {
        switch continuation {
        case .available(let number): .page(number)
        case .end: .end
        case .unknown: .unknown
        case .failed(let error): .failed(WUSTOperation.laundryDiscovery.failure(for: error))
        case .networkFailure(let code):
            .failed(WUSTOperation.laundryDiscovery.failure(for: URLError(code)))
        }
    }
}
