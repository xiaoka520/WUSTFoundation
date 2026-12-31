import Foundation

// Synthetic pagination variants. A smaller pageSize must also change the requested offset.
enum LaundrySamples {
    static let headChanged = TestLocked(false)

    static func list(scenario: String, page: Int, size: Int) throws -> [String: Any] {
        let total: Int
        let items: [[String: Any]]
        switch scenario {
        case "limited", "limited-marker", "changed-count", "changed-head":
            if scenario == "changed-head", page == 2 { headChanged.withLock { $0 = true } }
            let shifted = scenario == "changed-head" && headChanged.withLock { $0 }
            let rows = [order(id: shifted ? "replaced" : "a", status: 3), order(id: "b", status: 3),
                        order(id: "running-washer")]
            total = scenario == "limited-marker" ? 1 : scenario == "changed-count" && page == 2 ? 4 : rows.count
            items = Array(rows.dropFirst((page - 1) * size).prefix(min(size, 2)))
        case "fixture+token":
            total = size == 100 ? 1 : 12
            items = page == 1 ? (0..<(size - 1)).map { order(id: "done-\($0)", status: 3) } +
                [order(id: "running-water", washer: false)] :
                [order(id: "running-washer"), order(id: "completed", status: 3)]
        default:
            total = scenario == "truncated" ? 101 : 1
            let count: Int
            switch scenario {
            case "no-history": count = 0
            case "oversize": count = size + 1
            case "repeat": count = size
            case "truncated": count = page == 1 ? 3 : 0
            case "exact": count = page == 1 ? size : 0
            case "marker": count = page == 1 ? size : 1
            default: throw URLError(.userAuthenticationRequired)
            }
            items = (0..<count).map { order(id: scenario == "repeat" ? "r-\($0)" : "p-\(page)-\($0)", status: 3) }
        }
        return ["code": 0, "data": ["total": total, "items": items]]
    }

    static let orderDetails = [
        "missing": #"{"code":0,"data":{}}"#,
        "null": #"{"code":0,"data":{"orderId":null}}"#,
        "type": #"{"code":0,"data":{"orderId":true}}"#,
        "format": #"{"code":0,"data":{"orderId":" "}}"#,
        "3": #"{"code":0,"data":{"orderId":4}}"#,
        "negative": #"{"code":0,"data":{"orderId":"negative","remainTime":-1}}"#,
        "negativeText": #"{"code":0,"data":{"orderId":"negativeText","remainTime":"-5"}}"#,
        "absent": #"{"code":0,"data":{"orderId":"absent"}}"#,
        "zero": #"{"code":0,"data":{"orderId":"zero","remainTime":0}}"#
    ]

    static func order(id: String, status: Int = 2, washer: Bool = true) -> [String: Any] {
        var item: [String: Any] = [
            "id": id, "orderType": washer ? 1 : 3, "orderStatus": status, "machineName": "测试设备",
            "parentTypeId": washer ? "c9892cb4-bd78-40f6-83c2-ba73383b090a" : "other"
        ]
        switch id {
        case "done-0", "running-water", "running-washer": item["createTime"] = "2026-11-09 21:00:00"
        case "done-1": item["createTime"] = NSNull()
        case "done-2": item["createTime"] = 123
        case "done-3": item["createTime"] = "2026-02-30 12:00:00"
        case "done-4": item["createTime"] = ""
        default: break
        }
        return item
    }
}
