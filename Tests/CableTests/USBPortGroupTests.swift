import Foundation
import Testing
@testable import Cable

@Suite struct USBPortGroupTests {
    private let states = FixtureLoader.array("PortStates")
    private let devices = FixtureLoader.array("USBDevices")

    /// The fixture Mac has a dock hub on port 5 and a keyboard on port 6, both hanging
    /// from the same internal root hub.
    private func fixtureTree() -> [USBDeviceNode] {
        IORegistryParser.attributeUSBPorts(devices: IORegistryParser.parseUSBDevices(devices), states: states)
    }

    @Test func keyboardOnAnotherPortIsNotNestedInTheDockBranch() throws {
        let groups = USBDeviceGrouping.portGroups(fixtureTree())
        let port5 = try #require(groups.first { $0.portNumber == 5 })
        let port6 = try #require(groups.first { $0.portNumber == 6 })

        #expect(port5.nodes.contains { $0.name == "Air75 V3" } == false)
        #expect(port6.nodes.map(\.name) == ["Air75 V3"])
        #expect(port6.roots.first?.portNumber == 6)
    }

    @Test func portGroupsKeepTheHubChainOfTheirOwnPort() throws {
        let groups = USBDeviceGrouping.portGroups(fixtureTree())
        let port5 = try #require(groups.first { $0.portNumber == 5 })
        let hub = try #require(port5.roots.first)
        #expect(hub.name == "USB2.0 Hub")
        // The nested VIA hub and the storage behind it stay in the port-5 tree.
        #expect(hub.children.map(\.name) == ["USB2.0 Hub", "Air75 V3 Dongle", "USB Receiver"])
        // Both the USB 2 and the USB 3 dock hubs sit on port 5.
        #expect(port5.roots.map(\.name) == ["USB2.0 Hub", "USB3.1 Hub"])
        #expect(port5.attachedDeviceNames == ["USB Storage", "Air75 V3 Dongle", "USB Receiver", "USB 10_100_1000 LAN"])
        #expect(port5.deviceCount == 7)
    }

    @Test func groupsAreOrderedByPortWithTheInternalTreeLast() {
        let groups = USBDeviceGrouping.portGroups(fixtureTree())
        #expect(groups.map(\.portNumber) == [5, 6, nil])
        let builtIn = groups.last
        // The Mac's own hubs carried no device of their own once the ports took theirs.
        #expect(builtIn?.nodes.map(\.name) == ["USB2 Hub", "USB3 Gen2 Hub"])
        #expect(builtIn?.isWorthShowing == false)
    }

    @Test func aDeviceBelowItsParentPortJoinsThePortsGroup() {
        let macHub = USBDeviceNode(
            locationID: 0x02100000, name: "USB2 Hub", isHub: true,
            children: [
                USBDeviceNode(locationID: 0x02110000, name: "Dock Hub", isHub: true, portNumber: 5,
                              children: [USBDeviceNode(locationID: 0x02111000, name: "Keyboard", portNumber: 6)]),
            ]
        )
        let groups = USBDeviceGrouping.portGroups([macHub])
        // The internal root hub keeps a group of its own, which stays hidden: nothing hangs from it.
        #expect(groups.map(\.portNumber) == [5, 6, nil])
        #expect(groups.last?.isWorthShowing == false)
        #expect(groups.first { $0.portNumber == 5 }?.nodes.map(\.name) == ["Dock Hub"])
        #expect(groups.first { $0.portNumber == 6 }?.nodes.map(\.name) == ["Keyboard"])
    }

    @Test func builtInDevicesWithNoPortStayVisible() {
        let macHub = USBDeviceNode(
            locationID: 0x02100000, name: "USB2 Hub", isHub: true,
            children: [USBDeviceNode(locationID: 0x02101000, name: "FaceTime Camera")]
        )
        let groups = USBDeviceGrouping.portGroups([macHub])
        #expect(groups.count == 1)
        #expect(groups.first?.portNumber == nil)
        #expect(groups.first?.isWorthShowing == true)
        #expect(groups.first?.attachedDeviceNames == ["FaceTime Camera"])
    }

    @Test func groupingKeepsEveryDevice() {
        let tree = fixtureTree()
        let before = tree.flatMap(USBPortGroup.flatten)
        let after = USBDeviceGrouping.portGroups(tree).flatMap(\.nodes)
        #expect(before.count == after.count)
        #expect(Set(before.compactMap(\.locationID)) == Set(after.compactMap(\.locationID)))
    }
}
