import Darwin
import Foundation
import WUSTFoundation
@main
struct WUSTLaundryDemo {
    static func main() async {
        do {
            log("洗衣演示。设备平台：输入 1 查询洗衣机，2 测试登录，3 查询使用中洗衣机剩余时间，4 扫码设备及启动准备。自助洗衣：5 查询附近洗衣房，0 退出。")
            switch readInput() {
            case "1": try await showDevices()
            case "2": try await testLogin()
            case "3": try await showRunningWashers()
            case "5": try await showSmartLaundryStores()
            case "4":
                guard let credential = try LaundryDemoCredentialStore().load() else {
                    log("暂无已保存的设备平台登录，请先运行菜单 2 完成登录。")
                    return
                }
                try await LaundryDeviceStartDemo.run(credential: credential)
            default: return
            }
        } catch let failure as WUSTFailure {
            if let binding = failure.pendingPayment {
                do { try LaundryDeviceStartDemo.saveBinding(binding) }
                catch { log("绑定文件保存失败，请保留订单编号，勿重新下单。") }
                log("订单已创建，请在菜单 4 查询原订单，勿重复下单。")
            }
            log(failure.localizedDescription)
        } catch let error as LaundryDeviceStartError {
            log(message(for: error))
        } catch let error as LaundryQueryError {
            log(message(for: error))
        } catch let error as LaundryAuthError {
            log(message(for: error))
        } catch let error as URLError {
            log("网络请求失败（\(error.code.rawValue)）。")
        } catch LaundryDemoCredentialStore.StoreError.keychain(let status) {
            log("钥匙串操作失败（\(status)）。")
        } catch {
            log("测试未完成（\(type(of: error))）。")
        }
    }
    private static func showSmartLaundryStores() async throws {
        let service = SmartLaundryDiscovery()
        log("回车查询黄家湖，或输入纬度,经度（例如 30.439405,114.268024）：")
        guard let input = readInput() else { return }
        let point = input.isEmpty ? ["30.439405", "114.268024"] : input.components(separatedBy: ",")
        guard point.count == 2, let lat = Double(point[0].trimmingCharacters(in: .whitespaces)),
              let lon = Double(point[1].trimmingCharacters(in: .whitespaces)),
              (-90...90).contains(lat), (-180...180).contains(lon) else { throw SmartLaundryError.invalidInput }
        log("输入门店关键词，回车查全部：")
        guard let keyword = readInput() else { return }
        log("输入自助洗衣手机号并回车发送登录短信，或输入 t 使用已有令牌，直接回车退出：")
        guard let phone = readInput(), !phone.isEmpty else { return }
        let credential: SmartLaundryCredential
        if phone == "t" {
            var buffer = [CChar](repeating: 0, count: 4096)
            credential = try buffer.withUnsafeMutableBufferPointer { bytes in
                guard let address = bytes.baseAddress else { throw SmartLaundryError.invalidInput }
                defer { _ = memset(address, 0, bytes.count) }
                guard readpassphrase("自助洗衣令牌（不含 Bearer）：", address, bytes.count, RPP_REQUIRE_TTY) != nil
                else { throw SmartLaundryError.invalidInput }
                return try SmartLaundryCredential(token: String(cString: address))
            }
        } else {
            try await service.sendSMSCode(to: phone)
            guard let code = readSMSCode(), !code.isEmpty else { return }
            credential = try await service.login(mobile: phone, code: code)
        }
        var page = 1
        while true {
            let stores = try await service.fetchNearbyStores(credential: credential, latitude: lat,
                                                             longitude: lon, page: page, keyword: keyword)
            log("附近 2 公里 · 第 \(page) 页 · 空闲/总数")
            if stores.isEmpty { log("本页没有匹配的洗衣房。") }
            for (index, store) in stores.enumerated() {
                let distance = store.distanceMeters.map { String(format: " %.0f 米", $0) } ?? ""
                log("\(index + 1). \(store.name)\(distance)  \(store.idleWashers)/\(store.totalWashers)")
            }
            log("输入序号查看机型，n 下一页，p 上一页，r 刷新，回车退出：")
            guard let choice = readInput(), !choice.isEmpty else { return }
            if choice == "n" { page += 1; continue }
            if choice == "p" { page = max(1, page - 1); continue }
            if choice == "r" { continue }
            guard let index = Int(choice), index > 0, index <= stores.count else { log("序号无效。"); continue }
            let store = stores[index - 1]
            let groups = try await service.fetchMachineGroups(storeID: store.id, credential: credential)
            log("\(store.name) · 按机型统计")
            if groups.isEmpty { log("暂无机型数据。") }
            for group in groups {
                let wait = group.waitMinutes.map { "，预计等待 \($0) 分钟" } ?? ""
                log("\(group.name)  \(group.idle)/\(group.total)\(wait)")
            }
            log("回车返回列表，输入 q 退出。")
            guard readInput() == "" else { return }
        }
    }
    private static func showRunningWashers() async throws {
        guard let credential = try LaundryDemoCredentialStore().load() else {
            log("暂无已保存的设备平台登录，请先运行菜单 2 完成登录。")
            return
        }
        let service = LaundryOrderService()
        log("正在查询使用中的洗衣机订单……")
        var snapshots = try await service.fetchRunningWashers(credential: credential)
        var monitors = snapshots.map {
            LaundryOrderMonitor(orderID: $0.order.id, credential: credential, service: service, initialSnapshot: $0)
        }
        while true {
            if snapshots.isEmpty { log("当前没有使用中的洗衣机订单。") }
            for snapshot in snapshots {
                showSnapshot(snapshot)
            }
            log("输入 1 更新当前订单剩余时间，2 重新查找使用中订单，3 持续监测，其他输入退出。")
            switch readInput() {
            case "1":
                var updated: [LaundryOrderSnapshot] = []
                for monitor in monitors { updated.append(try await monitor.currentSnapshot()) }
                snapshots = updated
            case "2":
                snapshots = try await service.fetchRunningWashers(credential: credential)
                monitors = snapshots.map {
                    LaundryOrderMonitor(orderID: $0.order.id, credential: credential, service: service, initialSnapshot: $0)
                }
            case "3":
                guard snapshots.contains(where: { $0.order.orderStatus == 2 }) else {
                    log("当前没有可监测的订单。")
                    continue
                }
                log("正在持续监测。可按 Ctrl+C 停止。")
                try await watchRunningWashers(snapshots: snapshots, monitors: monitors)
                return
            default:
                return
            }
        }
    }
    private static func watchRunningWashers(
        snapshots: [LaundryOrderSnapshot], monitors: [LaundryOrderMonitor]
    ) async throws {
        var running = zip(snapshots, monitors).filter { $0.0.order.orderStatus == 2 }
        while !running.isEmpty {
            let now = Date()
            let delay = running.compactMap { snapshot, _ in snapshot.remainingSeconds(at: now) }
                .filter { $0 > 0 }.min() ?? 10
            try await Task.sleep(for: .seconds(min(delay, 10)))
            var stillRunning: [(LaundryOrderSnapshot, LaundryOrderMonitor)] = []
            for (snapshot, monitor) in running {
                do {
                    let updated = try await monitor.currentSnapshot()
                    showSnapshot(updated)
                    if updated.order.orderStatus == 2 { stillRunning.append((updated, monitor)) }
                } catch let failure as WUSTFailure where failure.recovery == .retryLater {
                    log(failure.localizedDescription)
                    stillRunning.append((snapshot, monitor))
                } catch let error as URLError where error.code != .cancelled {
                    log("查询订单失败（\(error.code.rawValue)），稍后重试。")
                    stillRunning.append((snapshot, monitor))
                } catch LaundryQueryError.unexpectedStatusCode(let status) where (500..<600).contains(status) {
                    log("设备平台暂时无法查询订单（HTTP \(status)），稍后重试。")
                    stillRunning.append((snapshot, monitor))
                }
            }
            running = stillRunning
        }
    }
    private static func showSnapshot(_ snapshot: LaundryOrderSnapshot) {
        let name = snapshot.order.machineName ?? "未提供设备名"
        guard snapshot.order.orderStatus == 2 else {
            let status = snapshot.order.orderStatus == 3 ? "已完成" : "状态已变化（\(snapshot.order.orderStatus)）"
            log("\(name)，\(status)。")
            return
        }
        if let seconds = snapshot.remainingSeconds(at: Date()) {
            if seconds == 0 {
                log("\(name)，预计时间已到，等待设备平台确认完成。")
            } else {
                log("\(name)，剩余时间 \(seconds / 60) 分 \(seconds % 60) 秒。")
            }
        } else {
            log("\(name)，剩余时间未提供。")
        }
        if let end = snapshot.estimatedCompletionTime {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            log("预计结束 \(formatter.string(from: end))（北京时间）。")
        }
    }
    private static func showDevices() async throws {
        let service = LaundryDeviceService()
        log("正在查询武汉科技大学黄家湖校区附近的洗衣机……")
        let page = try await service.fetchNearbyShops()
        guard !page.items.isEmpty else {
            log("附近没有查到洗衣机门店。")
            return
        }
        log("附近共 \(page.total) 家门店，本页显示 \(page.items.count) 家。")
        for (index, shop) in page.items.enumerated() {
            let available = shop.freeMachine.map(String.init) ?? "未知"
            let total = shop.machineCount.map(String.init) ?? "未知"
            log("\(index + 1). \(shop.name)，空闲 \(available) / 总数 \(total)")
        }
        log("输入门店编号查看空闲设备，回车默认选 1，输入 0 退出。")
        guard let choice = readInput(),
              let index = choice.isEmpty ? 1 : Int(choice),
              index > 0, index <= page.items.count else { return }
        let shop = page.items[index - 1]
        let inventory = try await service.fetchInventory(for: shop)
        let total = inventory.shop.machineCount.map(String.init) ?? "未知"
        log("\(inventory.shop.name)　设备总数 \(total)，空闲 \(inventory.availableDevices.count) 台。")
        if inventory.allDevices != nil {
            log("全部设备均为空闲，以下名单同时覆盖全部设备。")
        } else {
            log("设备平台本次仅返回空闲设备明细。")
        }
        for device in inventory.availableDevices {
            log("- \(device.name)")
        }
    }
    private static func testLogin() async throws {
        let auth = LaundryAuthService()
        let store = LaundryDemoCredentialStore()
        log("输入 1 验证已保存的登录，2 申请短信并登录，3 清除本地登录，0 退出。")
        switch readInput() {
        case "1":
            guard let saved = try store.load() else {
                log("暂无已保存的登录。首次测试请选择 2。")
                return
            }
            let restored = try await auth.restore(saved)
            try store.save(restored)
            let seconds = max(0, restored.lastVerifiedAt.timeIntervalSince(restored.firstVerifiedAt))
            log("设备平台服务端确认登录仍有效。同一凭据至少已验证可用 \(Int(seconds / 60)) 分钟。")
        case "2":
            log("请输入设备平台手机号，提交后将申请一条登录短信。")
            guard let phone = readInput(), !phone.isEmpty else { return }
            try await auth.sendSMSCode(to: phone)
            guard let code = readSMSCode(), !code.isEmpty else { return }
            let credential = try await auth.login(phone: phone, smsCode: code)
            try store.save(credential)
            log("设备平台登录已通过服务端验证，凭据已保存到本机钥匙串。")
        case "3":
            try store.clear()
            log("已清除本机保存的设备平台登录。")
        default:
            return
        }
    }
    private static func readSMSCode() -> String? {
        var buffer = [CChar](repeating: 0, count: 32)
        let hiddenInput = buffer.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let address = buffer.baseAddress else { return nil }
            defer { _ = memset(address, 0, buffer.count) }
            guard readpassphrase("请输入收到的验证码（输入时隐藏）：", address, buffer.count, RPP_REQUIRE_TTY) != nil else {
                return nil
            }
            return String(cString: address).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let hiddenInput { return hiddenInput }
        log("请输入收到的验证码：")
        return readInput()
    }
    private static func readInput() -> String? {
        readLine()?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
    private static func message(for error: LaundryQueryError) -> String {
        return error.localizedDescription
    }
    private static func message(for error: LaundryDeviceStartError) -> String {
        return error.localizedDescription
    }
    private static func message(for error: LaundryAuthError) -> String {
        return error.localizedDescription
    }
}
