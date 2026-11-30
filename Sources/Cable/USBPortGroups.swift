import Foundation

/// The USB devices behind one physical port, or behind the Mac's own hub.
///
/// IORegistry nests every device under its parent hub, so a keyboard on port 6 and a
/// dock hub on port 5 share the Mac's internal root hub as their parent. Drawn as one
/// tree, the keyboard then hangs underneath the dock's branch and reads as if it were
/// plugged into the same port. Grouping splits that tree at every port boundary: each
/// group holds the device plugged into its port plus the hubs and devices behind it.
public struct USBPortGroup: Sendable, Hashable, Identifiable {
    /// `nil` for devices no USB-C port could be attributed to (the Mac's internal tree).
    public var portNumber: Int?
    /// The devices plugged into that port, each with what hangs behind it.
    public var roots: [USBDeviceNode]

    public init(portNumber: Int?, roots: [USBDeviceNode]) {
        self.portNumber = portNumber
        self.roots = roots
    }

    public var id: String { portNumber.map { "port-\($0)" } ?? "built-in" }

    /// Every node in this group, the roots included, in tree order.
    public var nodes: [USBDeviceNode] { roots.flatMap(USBPortGroup.flatten) }

    public var deviceCount: Int { nodes.count }

    /// Non-hub devices behind this port, in tree order: what a person actually plugged in.
    /// The device on the port itself is left out (the port row already names it), and so are
    /// the hubs that only carry the rest.
    public var attachedDeviceNames: [String] {
        var names: [String] = []
        func walk(_ node: USBDeviceNode) {
            if !node.isHub { names.append(node.name) }
            node.children.forEach(walk)
        }
        roots.forEach { $0.children.forEach(walk) }
        return names
    }

    /// Whether the group says anything a person needs. The Mac's own root hubs carry no
    /// device of their own once the port groups have taken theirs, so they are dropped
    /// instead of adding empty branches back to the tree.
    public var isWorthShowing: Bool {
        if portNumber != nil { return true }
        return nodes.contains { !$0.isHub }
    }

    static func flatten(_ node: USBDeviceNode) -> [USBDeviceNode] {
        [node] + node.children.flatMap(flatten)
    }
}

public enum USBDeviceGrouping {
    /// Splits the parsed tree into one group per port, in port order, with the Mac's
    /// internal devices last. Children that belong to another port are lifted out of
    /// their parent's branch into their own group rather than being nested under it.
    public static func portGroups(_ devices: [USBDeviceNode]) -> [USBPortGroup] {
        var buckets: [Int?: [USBDeviceNode]] = [:]
        var pending = devices
        while !pending.isEmpty {
            let node = pending.removeFirst()
            let port = node.portNumber
            var lifted: [USBDeviceNode] = []
            let pruned = prune(node, port: port, lifted: &lifted)
            buckets[port, default: []].append(pruned)
            pending.append(contentsOf: lifted)
        }
        return buckets
            .map { port, roots in
                USBPortGroup(portNumber: port, roots: roots.sorted { ($0.locationID ?? 0) < ($1.locationID ?? 0) })
            }
            .sorted { lhs, rhs in
                let left = lhs.portNumber ?? Int.max
                let right = rhs.portNumber ?? Int.max
                if left != right { return left < right }
                return (lhs.roots.first?.locationID ?? 0) < (rhs.roots.first?.locationID ?? 0)
            }
    }

    /// Keeps the children that belong to `port` and hands back the ones that do not, so the
    /// caller can start a group for each of them.
    private static func prune(_ node: USBDeviceNode, port: Int?, lifted: inout [USBDeviceNode]) -> USBDeviceNode {
        var copy = node
        var kept: [USBDeviceNode] = []
        for child in node.children {
            if child.portNumber == port {
                kept.append(prune(child, port: port, lifted: &lifted))
            } else {
                lifted.append(child)
            }
        }
        copy.children = kept
        return copy
    }
}
