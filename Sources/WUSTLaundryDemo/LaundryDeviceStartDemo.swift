import Foundation
import WUSTFoundation

enum LaundryDeviceStartDemo {
    static func run(credential: LaundryCredential) async throws {
        log("输入 1 扫码查看设备及模式，2 继续已有订单的预支付，3 查询已有订单状态，其他输入返回。")
        switch readInput() {
        case "1": try await scanAndPrepare(credential: credential)
        case "2":
            log("请输入此前保存的支付方式绑定文件路径：")
            guard let path = readInput(), !path.isEmpty else { return }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 20_000 else { return }
            let binding = try JSONDecoder().decode(LaundryPaymentBinding.self, from: Data(contentsOf: url))
            log("订单 \(binding.orderID)，支付方式编号 \(binding.method.rawValue)。输入 PREPAY 继续，其他输入取消：")
            guard readInput() == "PREPAY" else { return }
            let payment = try await LaundryDeviceStartService().preparePayment(binding: binding, credential: credential)
            try save(payment: payment, binding: binding)
            try await queryAfterPayment(orderID: binding.orderID, credential: credential)
        case "3":
            log("请输入要查询的本人订单 ID：")
            guard let orderID = readInput(), !orderID.isEmpty else { return }
            try await showStatus(orderID: orderID, credential: credential)
        default: return
        }
    }

    private static func scanAndPrepare(credential: LaundryCredential) async throws {
        log("粘贴设备二维码内容，或输入包含二维码的本地图片路径：")
        guard let input = readInput(), !input.isEmpty else { return }
        let path = (input as NSString).expandingTildeInPath
        let code: LaundryQRCode
        if FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 20_000_000 else { throw LaundryDeviceStartError.invalidImage }
            code = try LaundryQRCodeReader().read(imageData: Data(contentsOf: url))
        } else {
            code = try LaundryQRCode(scannedText: input)
        }
        let service = LaundryDeviceStartService()
        let options = try await service.fetchOptions(qrCode: code, credential: credential)
        log("设备：\(options.device.name)")
        if let name = options.device.organizationName { log("所属门店：\(name)") }
        if let category = options.scannedDevice.categoryName { log("类别：\(category)") }
        guard !options.modes.isEmpty else { log("服务器未提供可选模式。"); return }
        for (index, mode) in options.modes.enumerated() {
            log("\(index + 1). \(mode.name)，标价 ￥\(mode.price)\(mode.unit.map { "/" + $0 } ?? "")")
            if let feature = mode.feature, !feature.isEmpty { log("   \(feature)") }
        }
        let methods = Array(Set(options.device.payTypes)).sorted()
        guard !methods.isEmpty else { log("服务器未提供支付方式。"); return }
        let method: LaundryPaymentMethod
        if methods.count == 1 {
            method = try service.selectPaymentMethod(options: options)
        } else {
            log("服务器提供支付方式编号：\(methods.map(String.init).joined(separator: ", "))。13 为支付宝 App，其他编号的含义尚未核实。")
            log("输入要绑定的支付方式编号，其他输入取消：")
            guard let input = readInput(), let raw = Int(input), let selected = LaundryPaymentMethod(rawValue: raw) else { return }
            method = try service.selectPaymentMethod(options: options, preferred: selected)
        }
        log("本订单绑定支付方式编号：\(method.rawValue)。宿主 App 需支持其对应支付流程。")
        log("输入模式序号，其他输入取消：")
        guard let input = readInput(), let number = Int(input), number > 0, number <= options.modes.count else { return }
        let mode = options.modes[number - 1]
        log("即将为「\(options.device.name)」创建「\(mode.name)」的一次订单，当前标价 ￥\(mode.price)。最终金额以支付页为准。")
        log("输入 CREATE 确认创建订单并按绑定方式申请预支付参数，其他输入取消：")
        guard readInput() == "CREATE" else { return }
        let prepared = try await service.prepareStart(options: options, modeID: mode.skuID, paymentMethod: method, credential: credential)
        log("订单已创建：\(prepared.trade.orderID)。等待完成支付。")
        try saveBinding(prepared.binding)
        try save(payment: prepared.payment, binding: prepared.binding)
        try await queryAfterPayment(orderID: prepared.trade.orderID, credential: credential)
    }

    private static func queryAfterPayment(orderID: String, credential: LaundryCredential) async throws {
        log("本 Demo 不内置支付执行流程。App 按绑定方式处理支付参数后，输入 1 查询该订单状态，其他输入退出。")
        while readInput() == "1" {
            try await showStatus(orderID: orderID, credential: credential)
            log("输入 1 再次查询，其他输入退出。")
        }
    }

    private static func showStatus(orderID: String, credential: LaundryCredential) async throws {
        let snapshot = try await LaundryDeviceStartService().fetchStartStatus(orderID: orderID, credential: credential)
        switch snapshot.order.orderStatus {
        case 2: log("服务端订单已进入运行状态。")
        case 3: log("服务端订单已完成。")
        default: log("服务端订单状态为 \(snapshot.order.orderStatus)，尚未确认运行。")
        }
        if let seconds = snapshot.remainingSeconds(at: Date()) { log("预计剩余 \(seconds) 秒。") }
    }

    private static func save(payment: LaundryPayment, binding: LaundryPaymentBinding) throws {
        struct Export: Encodable {
            let orderID: String
            let payType: Int
            let gateway: String
            let prepayParam: String
        }
        let data = try JSONEncoder().encode(Export(orderID: binding.orderID, payType: binding.method.rawValue,
                                                   gateway: payment.gateway, prepayParam: payment.prepayParameters))
        let file = try saveData(data, prefix: "payment")
        log("支付参数文件：\(file.path)")
        log("该文件包含支付授权参数，请在本机交给对应支付适配器，使用后删除。未知编号不表示校园卡已接通。")
    }

    static func saveBinding(_ binding: LaundryPaymentBinding) throws {
        let file = try saveData(JSONEncoder().encode(binding), prefix: "binding")
        log("支付方式绑定文件：\(file.path)")
    }

    private static func saveData(_ data: Data, prefix: String) throws -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WUSTLaundryDemo/Payments", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appendingPathComponent("\(prefix)-\(UUID().uuidString).json")
        try data.write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    private static func readInput() -> String? { readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func log(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
}
