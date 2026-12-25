@preconcurrency import CoreBluetooth
import Foundation

private extension WasherField {
    var uuid: CBUUID {
        CBUUID(string: rawValue.count == 8 ? rawValue + "-79A1-44DE-A67E-11071F138630" : rawValue)
    }
}

/// A single foreground connection. Delegate callbacks and the command queue share the main actor.
@MainActor final class WasherRadio: NSObject, WasherLink, @preconcurrency CBCentralManagerDelegate,
                                   @preconcurrency CBPeripheralDelegate {
    private enum Step: Equatable {
        case power, scan, connect, services, fields, read(WasherField), write(WasherField), notify(WasherField), packet
    }
    private var step: Step?
    private var pending: CheckedContinuation<Data, Error>?
    private var timer: Task<Void, Never>?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var target: WasherTarget?
    private var service: CBUUID?
    private var fields = [CBUUID: CBCharacteristic]()
    private var packets = [Data]()
    private var failed = false

    private func wait(_ step: Step, seconds: Int = 6, _ start: () -> Void) async throws -> Data {
        try Task.checkCancellation()
        guard pending == nil, !failed else { throw UJingBluetoothError.connection }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                self.step = step
                timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) } catch { return }
                    self?.fail(step == .scan ? .notFound : .connection)
                }
                start()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.close() }
        }
    }

    private func finish(_ result: Result<Data, Error> = .success(Data())) {
        timer?.cancel()
        timer = nil
        step = nil
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    private func fail(_ error: UJingBluetoothError) {
        failed = true
        finish(.failure(error))
    }

    func close() {
        failed = true
        finish(.failure(CancellationError()))
        if central?.isScanning == true { central?.stopScan() }
        peripheral?.delegate = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.delegate = nil
        central = nil
        peripheral = nil
        packets.removeAll()
        fields.removeAll()
    }

    func connect(_ target: WasherTarget) async throws {
        self.target = target
        let id = CBUUID(string: target.module == .nordic ?
                        "4A323000-79A1-44DE-A67E-11071F138630" : "6569A8E8-1C4D-A184-5C4B-3D365C6DF1F3")
        service = id
        _ = try await wait(.power, seconds: 30) { central = CBCentralManager(delegate: self, queue: .main) }
        _ = try await wait(.scan, seconds: 12) { central?.scanForPeripherals(withServices: nil) }
        guard let peripheral else { throw UJingBluetoothError.notFound }
        peripheral.delegate = self
        _ = try await wait(.connect, seconds: 10) { central?.connect(peripheral) }
        _ = try await wait(.services) { peripheral.discoverServices([id]) }
        guard let match = peripheral.services?.first(where: { $0.uuid == id }) else { throw UJingBluetoothError.connection }
        _ = try await wait(.fields) { peripheral.discoverCharacteristics(nil, for: match) }
    }

    func supports(_ field: WasherField) -> Bool { fields[field.uuid] != nil }

    func read(_ field: WasherField) async throws -> Data {
        guard let c = fields[field.uuid], c.properties.contains(.read) else {
            if field == .order { return Data() }
            throw UJingBluetoothError.connection
        }
        return try await wait(.read(field)) { peripheral?.readValue(for: c) }
    }

    func write(_ data: Data, to field: WasherField) async throws {
        try Task.checkCancellation()
        guard !failed, let peripheral, peripheral.state == .connected, let c = fields[field.uuid],
              !data.isEmpty else { throw UJingBluetoothError.connection }
        if c.properties.contains(.write), data.count <= peripheral.maximumWriteValueLength(for: .withResponse) {
            _ = try await wait(.write(field)) { peripheral.writeValue(data, for: c, type: .withResponse) }
        } else if c.properties.contains(.writeWithoutResponse), peripheral.canSendWriteWithoutResponse,
                  data.count <= peripheral.maximumWriteValueLength(for: .withoutResponse) {
            peripheral.writeValue(data, for: c, type: .withoutResponse)
        } else { throw UJingBluetoothError.connection }
    }

    func subscribe(_ field: WasherField) async throws {
        guard let c = fields[field.uuid], !c.properties.intersection([.notify, .indicate]).isEmpty else {
            throw UJingBluetoothError.connection
        }
        _ = try await wait(.notify(field)) { peripheral?.setNotifyValue(true, for: c) }
    }

    func receive() async throws -> Data {
        if !packets.isEmpty { return packets.removeFirst() }
        return try await wait(.packet) {}
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            if step == .power { finish() }
        } else if central.state != .unknown && central.state != .resetting { fail(.unavailable) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard step == .scan, let target else { return }
        var payloads = [Data]()
        if let raw = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data { payloads.append(raw) }
        if let services = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            payloads.append(contentsOf: services.values)
        }
        guard payloads.contains(where: target.matches) else { return }
        if let peripheral {
            if peripheral.identifier != device.identifier { fail(.ambiguous) }
            return
        }
        peripheral = device
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard let self, step == .scan else { return }
            self.central?.stopScan()
            finish()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if step == .connect && peripheral === self.peripheral { finish() }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail(.connection)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        fail(.connection)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard step == .services else { return }
        if error != nil { fail(.connection) } else { finish() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard step == .fields, service.uuid == self.service else { return }
        guard error == nil, let values = service.characteristics else { fail(.connection); return }
        for c in values {
            guard fields[c.uuid] == nil else { fail(.ambiguous); return }
            fields[c.uuid] = c
        }
        finish()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, let data = c.value else { fail(.connection); return }
        if case .read(let field) = step, c.uuid == field.uuid { finish(.success(data)) }
        else if c.uuid == WasherField.incoming.uuid {
            if step == .packet { finish(.success(data)) }
            else if packets.count < 256 { packets.append(data) }
            else { fail(.connection) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard case .write(let field) = step, c.uuid == field.uuid else { return }
        if error != nil { fail(.connection) } else { finish() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard case .notify(let field) = step, c.uuid == field.uuid else { return }
        if error != nil || !c.isNotifying { fail(.connection) } else { finish() }
    }
}
