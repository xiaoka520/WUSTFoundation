import Foundation

/// 分页查询的下一步。只沿服务确认的页码或链接继续查询。
public enum WUSTPageContinuation: Sendable, Equatable {
    case page(Int)
    case url(URL)
    case end
    /// 服务没有提供足以确定下一页的信息。
    case unknown
    /// 本页仍可使用。继续加载失败时保留具体原因。
    case failed(WUSTFailure)
}

/// 统一读取各类查询结果。保留各服务原始分页字段供业务使用。
public protocol WUSTPage: Sendable {
    associatedtype Item: Sendable
    var items: [Item] { get }
    var next: WUSTPageContinuation { get }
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
    public var next: WUSTPageContinuation {
        guard currentPage > 0, totalPages >= 0 else { return .unknown }
        return currentPage < totalPages ? .page(currentPage + 1) : .end
    }
}

extension CampusCardTransactionPage: WUSTPage {
    public var items: [CampusCardTransaction] { records }
    public var next: WUSTPageContinuation { hasMore ? .page(page + 1) : .end }
}

extension NoticePage: WUSTPage {
    public var next: WUSTPageContinuation {
        if let nextPageURL { return .url(nextPageURL) }
        guard let currentPage, let totalPages, currentPage >= totalPages else { return .unknown }
        return .end
    }
}

extension LaundryOrderPage: WUSTPage {
    public var next: WUSTPageContinuation { nextPage.map(WUSTPageContinuation.page) ?? .end }
}

extension LaundryWasherPage: WUSTPage {
    public var next: WUSTPageContinuation { nextPage.map(WUSTPageContinuation.page) ?? .end }
}

extension LaundryShopPage: WUSTPage {
    public var next: WUSTPageContinuation {
        guard let currentPage else { return total == items.count ? .end : .unknown }
        return PageBounds(page: currentPage, size: 10, total: total)?.next.map(WUSTPageContinuation.page) ?? .end
    }
}

extension SmartLaundryStorePage: WUSTPage {
    public var items: [SmartLaundryStore] { stores }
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
