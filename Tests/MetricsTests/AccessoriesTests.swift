import Foundation
import Testing
@testable import Metrics

private func profilerJSON(_ body: String) -> Data { Data(body.utf8) }

@Suite struct AccessoriesTests {
    // MARK: - IORegistry 解析

    @Test func parsesSingleKeyboardWithStringAndNumberPercent() {
        let stringPercent: [String: Any] = [
            "IOClass": "AppleDeviceManagementHIDEventService",
            "Product": "Magic Keyboard",
            "DeviceAddress": "AA:BB:CC:DD:EE:FF",
            "BatteryPercent": "82",
        ]
        let numberPercent: [String: Any] = [
            "IOClass": "AppleDeviceManagementHIDEventService",
            "Product": "Magic Keyboard",
            "DeviceAddress": "AA:BB:CC:DD:EE:FF",
            "BatteryPercent": NSNumber(value: 82),
        ]
        for entry in [stringPercent, numberPercent] {
            let readings = AccessoryBatterySampler.parseHID([entry])
            #expect(readings.count == 1)
            #expect(readings.first?.id == "aa:bb:cc:dd:ee:ff")
            #expect(readings.first?.name == "Magic Keyboard")
            #expect(readings.first?.kind == .keyboard)
            #expect(readings.first?.charge == 0.82)
        }
    }

    @Test func usesStableIDWithoutDeviceAddress() {
        let entry: [String: Any] = [
            "IOClass": "BNBMouseDevice",
            "Product": "MX Master",
            "BatteryPercent": NSNumber(value: 40),
        ]
        let reading = AccessoryBatterySampler.parseHID([entry]).first
        #expect(reading?.id == "mouse:mx master")
        #expect(reading?.kind == .mouse)
    }

    @Test func deduplicatesSameIDAndClampsCharge() {
        let entries: [[String: Any]] = [
            ["IOClass": "AppleHSBluetoothDevice", "DeviceName": "First", "DeviceAddress": "  AA:BB  ", "BatteryPercent": NSNumber(value: 150)],
            ["IOClass": "AppleHSBluetoothDevice", "DeviceName": "Second", "DeviceAddress": "aa:bb", "BatteryPercent": NSNumber(value: 20)],
            ["IOClass": "AppleHSBluetoothDevice", "DeviceName": "Negative", "BatteryPercent": NSNumber(value: -5)],
        ]
        let readings = AccessoryBatterySampler.parseHID(entries)
        // 150 超出範圍被跳過；-5 也跳過；只有 aa:bb 的 20 留下。
        #expect(readings.count == 1)
        #expect(readings.first?.id == "aa:bb")
        #expect(readings.first?.name == "Second")
        #expect(readings.first?.charge == 0.20)

        // 模型本身仍會把抽象數值 clamp 到 0...1。
        let clamped = AccessoryBatteryReading(id: "x", name: "X", kind: .other, charge: 5)
        #expect(clamped.charge == 1.0)
    }

    @Test func chargingStatusAndFlag() {
        let status: [String: Any] = [
            "IOClass": "AppleDeviceManagementHIDEventService", "Product": "Board",
            "BatteryPercent": NSNumber(value: 50), "BatteryStatus": "Charging",
        ]
        let flag: [String: Any] = [
            "IOClass": "AppleDeviceManagementHIDEventService", "Product": "Board",
            "BatteryPercent": NSNumber(value: 50), "BatteryStatusFlags": NSNumber(value: 2),
        ]
        let idle: [String: Any] = [
            "IOClass": "AppleDeviceManagementHIDEventService", "Product": "Board",
            "BatteryPercent": NSNumber(value: 50), "BatteryStatusFlags": NSNumber(value: 0),
        ]
        #expect(AccessoryBatterySampler.parseHID([status]).first?.isCharging == true)
        #expect(AccessoryBatterySampler.parseHID([flag]).first?.isCharging == true)
        #expect(AccessoryBatterySampler.parseHID([idle]).first?.isCharging == false)
    }

    @Test func skipsEntriesWithoutBatteryPercent() {
        let entry: [String: Any] = [
            "IOClass": "BNBTrackpadDevice", "Product": "Trackpad", "Name": "Fallback Name",
        ]
        #expect(AccessoryBatterySampler.parseHID([entry]).isEmpty)
    }

    // MARK: - system_profiler 解析

    @Test func parsesAirPodsWithLeftRightCaseAndPercentStrings() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"AirPods Pro":{"device_address":"11:22:33:44:55:66","device_minorType":"Headphones",
            "device_batteryLevelMain":"95%","device_batteryLevelLeft":"85",
            "device_batteryLevelRight":80,"device_batteryLevelCase":"70 %"}}
        ]}]}
        """)
        let reading = AccessoryBatterySampler.parseProfiler(json).first
        #expect(reading?.id == "11:22:33:44:55:66")
        #expect(reading?.name == "AirPods Pro")
        #expect(reading?.kind == .headphones)
        #expect(reading?.charge == 0.95)
        #expect(reading?.components.map(\.id) == [.left, .right, .chargingCase])
        #expect(reading?.components.map(\.charge) == [0.85, 0.80, 0.70])
    }

    @Test func chargeFallsBackToLowestComponentWithoutMain() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_minorType":"unknown","device_batteryLevelLeft":"82%",
            "device_batteryLevelRight":60}}
        ]}]}
        """)
        let reading = AccessoryBatterySampler.parseProfiler(json).first
        #expect(reading?.kind == .headphones) // 名稱含 Buds
        #expect(reading?.charge == 0.60)
        #expect(reading?.components.count == 2)
        #expect(reading?.id == "headphones:buds")
    }

    @Test func acceptsDeviceBatteryLevelKeyAndSkipsOutOfRange() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Bad":{"device_address":"a1","device_minorType":"Keyboard","device_batteryLevel":"101"}},
          {"Good":{"device_address":"a2","device_minorType":"Mouse","device_batteryLevel":55}}
        ]}]}
        """)
        let readings = AccessoryBatterySampler.parseProfiler(json)
        #expect(readings.count == 1)
        #expect(readings.first?.name == "Good")
        #expect(readings.first?.kind == .mouse)
        #expect(readings.first?.charge == 0.55)
    }

    @Test func toleratesMalformedJSONAndMissingConnected() {
        #expect(AccessoryBatterySampler.parseProfiler(profilerJSON("not json")).isEmpty)
        #expect(AccessoryBatterySampler.parseProfiler(profilerJSON("{}")).isEmpty)
        #expect(AccessoryBatterySampler.parseProfiler(profilerJSON("{\"SPBluetoothDataType\":[]}")).isEmpty)
        #expect(AccessoryBatterySampler.parseProfiler(
            profilerJSON("{\"SPBluetoothDataType\":[{\"device_connected\":[]}]}")
        ).isEmpty)
    }

    @Test func profilerIgnoresTheChargingCaseWhenTheEarbudsReportTheirOwnLevel() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_minorType":"Headset","device_batteryLevelLeft":"82",
            "device_batteryLevelRight":60,"device_batteryLevelCase":"100"}}
        ]}]}
        """)
        let reading = AccessoryBatterySampler.parseProfiler(json).first
        // The case is full while the right earbud is not; the headset's level must follow the buds.
        #expect(reading?.charge == 0.60)
        #expect(reading?.components.map(\.id) == [.left, .right, .chargingCase])
    }

    @Test func profilerStillUsesTheCaseWhenNothingElseReports() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_minorType":"Headset","device_batteryLevelCase":"40"}}
        ]}]}
        """)
        let reading = AccessoryBatterySampler.parseProfiler(json).first
        #expect(reading?.charge == 0.40)
        #expect(reading?.components.map(\.id) == [.chargingCase])
    }

    // MARK: - macOS 配件電源來源（pmset -g accps 的同一份資料）

    private func powerSource(_ overrides: [String: Any] = [:]) -> [String: Any] {
        var source: [String: Any] = [
            "Type": "Accessory Source",
            "Transport Type": "Bluetooth",
            "Name": "Wireless Headphones",
            "Accessory Category": "Headphone",
            "Part Identifier": "Single",
            "Current Capacity": 50,
            "Max Capacity": 100,
            "Is Charging": 0,
            "Accessory Identifier": "C81F7A21-2B40-D8BC-C4C0-35AE23272C04",
        ]
        for (key, value) in overrides { source[key] = value }
        return source
    }

    @Test func powerSourceReadsBluetoothHeadphonesTheProfilerDoesNotReport() {
        let reading = AccessoryPowerSourceReader.readings(from: [powerSource()]).first
        #expect(reading?.name == "Wireless Headphones")
        #expect(reading?.kind == .headphones)
        #expect(reading?.charge == 0.5)
        #expect(reading?.isCharging == false)
        #expect(reading?.components.isEmpty == true)
        #expect(reading?.id == "ps:headphones:wireless headphones")
    }

    @Test func powerSourceReadsChargingAndUsesTheDeviceCapacityScale() {
        let reading = AccessoryPowerSourceReader.readings(from: [
            powerSource(["Current Capacity": 3, "Max Capacity": 4, "Is Charging": 1]),
        ]).first
        #expect(reading?.charge == 0.75)
        #expect(reading?.isCharging == true)
    }

    @Test func powerSourceIgnoresNonBluetoothAndNonAccessoryEntries() {
        let usb = powerSource(["Transport Type": "USB"])
        let device = powerSource(["Type": "Internal Battery"])
        let noLevel = powerSource(["Current Capacity": nil])
        #expect(AccessoryPowerSourceReader.readings(from: [usb, device, noLevel]).isEmpty)
    }

    @Test func powerSourceIgnoresKeyboardsAndMice() {
        // 鍵盤與滑鼠已有 IORegistry／HID++ 來源；這條來源只補耳機，避免同名重複列。
        let mouse = powerSource(["Name": "Wireless Mouse", "Accessory Category": "Mouse"])
        let keyboard = powerSource(["Name": "Magic Keyboard", "Accessory Category": "Keyboard"])
        #expect(AccessoryPowerSourceReader.readings(from: [mouse, keyboard]).isEmpty)
    }

    @Test func powerSourceGroupsEarbudsAndIgnoresTheCaseForTheMainLevel() {
        let sources = [
            powerSource(["Name": "Buds", "Part Identifier": "Left", "Current Capacity": 80, "Is Charging": 1]),
            powerSource(["Name": "Buds", "Part Identifier": "Right", "Current Capacity": 60]),
            powerSource(["Name": "Buds Case", "Part Identifier": "Case", "Current Capacity": 100]),
        ]
        let readings = AccessoryPowerSourceReader.readings(from: sources)
        #expect(readings.count == 1)
        #expect(readings.first?.charge == 0.60)
        #expect(readings.first?.components.map(\.id) == [.left, .right])
        #expect(readings.first?.components.map(\.charge) == [0.80, 0.60])
        #expect(readings.first?.isCharging == true)
    }

    @Test func aCaseOnlySourceDoesNotBecomeAHeadphoneRow() {
        let readings = AccessoryPowerSourceReader.readings(from: [
            powerSource(["Name": "Buds Case", "Part Identifier": "Case", "Current Capacity": 100]),
        ])
        #expect(readings.isEmpty)
    }

    @Test func powerSourceGroupsACaseThatSharesTheBudsName() {
        // 所有部件同名時，盒子不是被丟掉，而是留在部件列裡；整機電量只取左右耳。
        let sources = [
            powerSource(["Name": "Buds", "Part Identifier": "Left", "Current Capacity": 80]),
            powerSource(["Name": "Buds", "Part Identifier": "Right", "Current Capacity": 60]),
            powerSource(["Name": "Buds", "Part Identifier": "Case", "Current Capacity": 100]),
        ]
        let reading = AccessoryPowerSourceReader.readings(from: sources).first
        #expect(reading?.charge == 0.60)
        #expect(reading?.components.map(\.id) == [.left, .right, .chargingCase])
        #expect(reading?.components.map(\.charge) == [0.80, 0.60, 1.0])
    }

    @Test func powerSourceIgnoresAnAccessoryThatIsNotPresent() {
        // 拔掉的配件若還在清單裡（`Is Present` 為 0），不能留一列上一次的電量；
        // 沒有這個鍵的舊系統仍照常保留。
        let gone = powerSource(["Is Present": 0])
        let here = powerSource(["Name": "Present Headphones", "Is Present": 1])
        let readings = AccessoryPowerSourceReader.readings(from: [gone, here])
        #expect(readings.map(\.name) == ["Present Headphones"])
    }

    @Test func powerSourceAddsHeadphonesNoOtherSourceKnows() {
        let source = AccessoryBatteryReading(id: "ps:headphones:wireless headphones", name: "Wireless Headphones",
                                             kind: .headphones, charge: 0.5)
        let readings = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: nil,
                                                        powerSources: [source])
        #expect(readings.map(\.id) == ["ps:headphones:wireless headphones"])
        #expect(readings.first?.charge == 0.5)
    }

    @Test func powerSourceLevelAndChargingWinForTheSameDevice() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_address":"11:22:33:44:55:66","device_minorType":"Headset",
            "device_batteryLevelMain":"90%"}}
        ]}]}
        """)
        let source = AccessoryBatteryReading(id: "ps:headphones:buds", name: "Buds", kind: .headphones,
                                             charge: 0.55, isCharging: true)
        let readings = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: json,
                                                        powerSources: [source])
        #expect(readings.count == 1)
        // The device keeps the profiler's address id and name; macOS's own level wins.
        #expect(readings.first?.id == "11:22:33:44:55:66")
        #expect(readings.first?.name == "Buds")
        #expect(readings.first?.charge == 0.55)
        #expect(readings.first?.isCharging == true)
    }

    @Test func powerSourceChargingStateReplacesAnOlderChargingFlag() {
        // IORegistry 常把剛拔掉的配件留在充電狀態；系統的配件來源才是控制中心顯示的值，
        // 它說沒充電就不再畫充電條。
        let hid: [[String: Any]] = [[
            "IOClass": "AppleHSBluetoothDevice", "DeviceName": "Buds",
            "DeviceAddress": "11:22:33:44:55:66", "BatteryPercent": NSNumber(value: 90),
            "BatteryStatus": "Charging",
        ]]
        let source = AccessoryBatteryReading(id: "ps:headphones:buds", name: "Buds", kind: .headphones,
                                             charge: 0.55, isCharging: false)
        let reading = AccessoryBatterySampler.readings(hidProperties: hid, profilerJSON: nil,
                                                       powerSources: [source]).first
        #expect(reading?.id == "11:22:33:44:55:66")
        #expect(reading?.name == "Buds")
        #expect(reading?.charge == 0.55)
        #expect(reading?.isCharging == false)
    }

    @Test func powerSourceMatchesTheNameCaseInsensitively() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_address":"11:22:33:44:55:66","device_minorType":"Headset",
            "device_batteryLevelMain":"90%"}}
        ]}]}
        """)
        let source = AccessoryBatteryReading(id: "ps:headphones:buds", name: "  BUDS ",
                                             kind: .headphones, charge: 0.42)
        let readings = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: json,
                                                        powerSources: [source])
        #expect(readings.count == 1)
        #expect(readings.first?.charge == 0.42)
    }

    @Test func powerSourceComponentsFillInForAMatchedDevice() {
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_address":"11:22:33:44:55:66","device_minorType":"Headset",
            "device_batteryLevelMain":"90%","device_batteryLevelLeft":"90"}}
        ]}]}
        """)
        let source = AccessoryBatteryReading(
            id: "ps:headphones:buds", name: "Buds", kind: .headphones, charge: 0.7,
            components: [.init(id: .left, charge: 0.8), .init(id: .right, charge: 0.7)])
        let reading = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: json,
                                                       powerSources: [source]).first
        #expect(reading?.components.map(\.id) == [.left, .right])
        #expect(reading?.components.map(\.charge) == [0.80, 0.70])
    }

    @Test func aMatchedDeviceKeepsItsPartsWhenTheSystemOnlyKnowsTheLevel() {
        // 系統只回報整機電量時，卡片上的數字是系統的，左右耳仍是 profiler 最近一次讀到的
        // 值：兩條來源各自描述自己知道的部分，不互相發明數字。
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Buds":{"device_address":"11:22:33:44:55:66","device_minorType":"Headset",
            "device_batteryLevelLeft":"90","device_batteryLevelRight":"70"}}
        ]}]}
        """)
        let source = AccessoryBatteryReading(id: "ps:headphones:buds", name: "Buds", kind: .headphones,
                                             charge: 0.55)
        let reading = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: json,
                                                       powerSources: [source]).first
        #expect(reading?.charge == 0.55)
        #expect(reading?.components.map(\.id) == [.left, .right])
    }

    // MARK: - 合併與排序

    @Test func mergeKeepsHIDPriorityAndProfilerComponents() {
        let hid: [[String: Any]] = [[
            "IOClass": "AppleHSBluetoothDevice", "DeviceName": "HID Name",
            "DeviceAddress": "AA:BB", "BatteryPercent": NSNumber(value: 90),
            "BatteryStatus": "Charging",
        ]]
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Profiler Name":{"device_address":"aa:bb","device_minorType":"Headphones",
            "device_batteryLevelMain":"50%","device_batteryLevelLeft":"30",
            "device_batteryLevelCase":20}}
        ]}]}
        """)
        let readings = AccessoryBatterySampler.readings(hidProperties: hid, profilerJSON: json)
        #expect(readings.count == 1)
        #expect(readings.first?.name == "HID Name")
        #expect(readings.first?.charge == 0.90)
        #expect(readings.first?.isCharging == true)
        #expect(readings.first?.components.map(\.id) == [.left, .chargingCase])
        #expect(readings.first?.components.map(\.charge) == [0.30, 0.20])
    }

    @Test func mergeSortsByChargeThenName() {
        let hid: [[String: Any]] = [
            ["IOClass": "BNBMouseDevice", "Product": "Z Mouse", "BatteryPercent": NSNumber(value: 50)],
            ["IOClass": "BNBMouseDevice", "Product": "A Mouse", "BatteryPercent": NSNumber(value: 50)],
            ["IOClass": "BNBTrackpadDevice", "Product": "Low Trackpad", "BatteryPercent": NSNumber(value: 10)],
        ]
        let readings = AccessoryBatterySampler.readings(hidProperties: hid, profilerJSON: nil)
        #expect(readings.map(\.name) == ["Low Trackpad", "A Mouse", "Z Mouse"])
    }

    @Test func emptyInputsProduceNoReadings() {
        #expect(AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: nil).isEmpty)
    }

    // MARK: - 快取

    @Test func samplerCachesProfilerWithin60Seconds() {
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        let calls = Counter()
        let sampler = AccessoryBatterySampler(
            profilerOutput: { calls.tick(); return nil },
            now: { clock.now },
            hidProperties: { [] }
        )

        _ = sampler.sample()
        #expect(sampler.waitForProfilerRefresh(), "background profiler refresh publishes")
        _ = sampler.sample()
        #expect(calls.value == 1)
        clock.advance(AccessoryBatterySampler.profilerCacheInterval - 1)
        _ = sampler.sample()
        #expect(calls.value == 1)
        clock.advance(2)
        _ = sampler.sample()
        #expect(sampler.waitForProfilerRefresh(), "stale cache triggers one background refresh")
        #expect(calls.value == 2)
    }

    @Test func samplerDoesNotBlockOnSlowProfiler() {
        // A profiler that takes far longer than any sample must not make sample() wait:
        // the first call returns the (empty) cache immediately and only schedules the run.
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        let gate = DispatchSemaphore(value: 0)
        let sampler = AccessoryBatterySampler(
            profilerOutput: {
                _ = gate.wait(timeout: .now() + 10)
                return nil
            },
            now: { clock.now },
            hidProperties: { [] }
        )

        let started = Date()
        _ = sampler.sample()
        #expect(Date().timeIntervalSince(started) < 2, "sample returns without waiting for the profiler")
        // Concurrent samples while the refresh is in flight must not queue more runs.
        _ = sampler.sample()
        _ = sampler.sample()
        gate.signal()
        #expect(sampler.waitForProfilerRefresh(), "in-flight refresh eventually publishes")
    }

    @Test func samplerCachesHIDPropertiesWithinTTL() {
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        let scans = Counter()
        let sampler = AccessoryBatterySampler(
            profilerOutput: { nil },
            now: { clock.now },
            hidProperties: { scans.tick(); return [] }
        )

        _ = sampler.sample()
        _ = sampler.sample()
        #expect(scans.value == 1, "second sample within TTL reuses the HID scan")
        clock.advance(AccessoryBatterySampler.hidPropertiesCacheInterval - 1)
        _ = sampler.sample()
        #expect(scans.value == 1)
        clock.advance(2)
        _ = sampler.sample()
        #expect(scans.value == 2, "stale HID scan is refreshed")
    }

    @Test func systemProfilerHonorsDeadline() {
        // /bin/sleep outlives any short deadline: the runner must terminate it and return nil
        // instead of blocking forever on waitUntilExit.
        let started = Date()
        let data = AccessoryBatterySampler.runSystemProfiler(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], timeout: 0.5)
        #expect(data == nil, "timed-out child yields no data")
        #expect(Date().timeIntervalSince(started) < 5, "deadline bounds the wait")
    }

    @Test func systemProfilerHonorsDeadlineWithTheGlobalPoolSaturated() {
        // Holds every thread the global pool hands out for utility work: each block parks on the
        // gate without burning CPU, so anything that has to run there (the old wait and read
        // closures) cannot run at all until the gate is signalled below.
        let gate = DispatchSemaphore(value: 0)
        let running = DispatchSemaphore(value: 0)
        let queued = 80
        for _ in 0..<queued {
            DispatchQueue.global(qos: .utility).async {
                running.signal()
                gate.wait()
            }
        }
        // The gate is opened again right after the profiler call, and on the way out too, so
        // the pool is held for one call only and is released whatever the assertions say.
        var released = false
        func releasePool() {
            guard !released else { return }
            released = true
            for _ in 0..<queued { gate.signal() }
        }
        defer { releasePool() }
        // Wait until the pool stops handing out new threads: no worker started in 200 ms. That
        // is the saturated state the deadline has to survive. None may start at all when other
        // tests already hold the pool, which is the same state.
        var startedWorkers = 0
        while startedWorkers < queued, running.wait(timeout: .now() + 0.2) == .success {
            startedWorkers += 1
        }

        let started = Date()
        let data = AccessoryBatterySampler.runSystemProfiler(
            executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], timeout: 0.5)
        let elapsed = Date().timeIntervalSince(started)
        releasePool()

        #expect(data == nil, "timed-out child yields no data")
        #expect(elapsed < 5, "deadline bounds the wait with the global pool busy, took \(elapsed)s")
    }

    // MARK: - 新電量來源的合併

    @Test func newSourcesAreMergedWithExistingOnes() {
        let hidpp = AccessoryBatteryReading(id: "hidpp:046d:c547:2113000:1", name: "G502 X LIGHTSPEED", kind: .mouse, charge: 0.88, isCharging: true)
        let hidBattery = AccessoryBatteryReading(id: "hid:19f5:1028:2120000", name: "USB Keyboard", kind: .keyboard, charge: 0.50)
        let readings = AccessoryBatterySampler.readings(
            hidProperties: [],
            profilerJSON: nil,
            hidBattery: [hidBattery],
            hidpp: [hidpp]
        )
        // 兩個新來源都出現，且依電量低到高排序。
        #expect(readings.map(\.id) == [hidBattery.id, hidpp.id])
    }

    @Test func differentSourcesWithSameNameNeverMerge() {
        // USB 的 vid:pid:location id（hid/hidpp）與藍牙 address id 不可能相同；
        // 即使名稱一樣，也不能靠名稱模糊合併，否則兩支同名裝置會被壓成一筆。
        let hidpp = AccessoryBatteryReading(id: "hidpp:046d:c547:2113000:1", name: "G502 X LIGHTSPEED", kind: .mouse, charge: 0.88)
        let json = profilerJSON("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"G502 X LIGHTSPEED":{"device_address":"11:22:33:44:55:66","device_minorType":"Mouse",
            "device_batteryLevelMain":"20%"}}
        ]}]}
        """)
        let readings = AccessoryBatterySampler.readings(hidProperties: [], profilerJSON: json, hidpp: [hidpp])
        #expect(readings.count == 2)
        let charges = readings.map(\.charge).sorted()
        #expect(charges == [0.20, 0.88])
    }

    @Test func sampleWiresInjectedNewSources() {
        let hidBattery = AccessoryBatteryReading(id: "hid:test:a", name: "HID Device", kind: .keyboard, charge: 0.10)
        let hidpp = AccessoryBatteryReading(id: "hidpp:046d:test:b", name: "HIDPP Device", kind: .mouse, charge: 0.90)
        let sampler = AccessoryBatterySampler(
            profilerOutput: { nil },
            now: { Date() },
            hidProperties: { [] },
            hidBattery: { [hidBattery] },
            hidpp: { [hidpp] }
        )
        #expect(sampler.sample().map(\.id) == ["hid:test:a", "hidpp:046d:test:b"])
    }

    @Test func sampleWiresInjectedPowerSources() {
        let powerSource = AccessoryBatteryReading(id: "ps:headphones:test", name: "Headset",
                                                  kind: .headphones, charge: 0.30)
        let sampler = AccessoryBatterySampler(
            profilerOutput: { nil },
            now: { Date() },
            hidProperties: { [] },
            powerSources: { [powerSource] }
        )
        #expect(sampler.sample().map(\.id) == ["ps:headphones:test"])
        #expect(sampler.sample().first?.charge == 0.30)
    }

    @Test func newSourcesDoNotOverrideIORegistryBluetooth() {
        // IORegistry 的藍牙配件與新來源的 id 空間不同，兩者都保留，IORegistry 仍然決定名稱與充電狀態。
        let hid: [[String: Any]] = [[
            "IOClass": "AppleHSBluetoothDevice", "DeviceName": "Bluetooth Board",
            "DeviceAddress": "AA:BB", "BatteryPercent": NSNumber(value: 66),
            "BatteryStatus": "Charging",
        ]]
        let hidpp = AccessoryBatteryReading(id: "hidpp:046d:c547:2113000:1", name: "G502 X LIGHTSPEED", kind: .mouse, charge: 0.88)
        let readings = AccessoryBatterySampler.readings(hidProperties: hid, profilerJSON: nil, hidpp: [hidpp])
        #expect(readings.count == 2)
        let board = readings.first { $0.id == "aa:bb" }
        #expect(board?.name == "Bluetooth Board")
        #expect(board?.charge == 0.66)
        #expect(board?.isCharging == true)
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func tick() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
