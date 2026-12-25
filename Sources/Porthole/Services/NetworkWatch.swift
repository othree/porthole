import AVFoundation
import AppKit
import Network
import WebKit

/// Whether the Mac has a network connection, and notice of it coming back.
final class NetworkWatch {
    static let shared = NetworkWatch()
    /// Posted on the main thread when the connection comes back after being lost.
    static let cameBack = Notification.Name("PortholeNetworkCameBack")
    /// Posted on the main thread when the Mac stays online but by another way: another Wi-Fi, a hotspot, a VPN.
    /// Connections made the old way may be dead without saying so.
    static let changed = Notification.Name("PortholeNetworkChanged")

    private let monitor = NWPathMonitor()
    /// Assumed until the first report, which comes at once.
    private(set) var isOnline = true
    /// PORTHOLE_OFFLINE=from,to pretends there is no network between those seconds, for testing.
    private var pretendOffline = false
    /// The way out last seen while online: the interface, its addresses and the gateways.
    private var route: String?
    private var announceChange: DispatchWorkItem?
    /// When the way out last changed, so a stream that stalls just after is looked into sooner.
    private(set) var changedAt: TimeInterval = -.infinity

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let route = path.status == .satisfied ? Self.route(of: path) : nil
            DispatchQueue.main.async {
                self?.update(path.status == .satisfied)
                self?.noteRoute(route)
            }
        }
        monitor.start(queue: DispatchQueue(label: "porthole.network"))
        if let times = TestHooks.value("PORTHOLE_OFFLINE")?.split(separator: ",").compactMap({ Double($0) }), times.count == 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + times[0]) { [self] in
                pretendOffline = true
                update(false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + times[1]) { [self] in
                pretendOffline = false
                update(monitor.currentPath.status == .satisfied)
            }
        }
        // PORTHOLE_NETCHANGE=seconds pretends the network changed then, for testing.
        if let seconds = TestHooks.value("PORTHOLE_NETCHANGE").flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in announce(L("（測試）")) }
        }
    }

    /// Notices a different way out. Reports come in bursts while a network is joined, so it waits for them to settle.
    private func noteRoute(_ new: String?) {
        guard let new else { return }  // Going offline is told by `update`; the route is compared when back.
        defer { route = new }
        guard let old = route, old != new else { return }
        announceChange?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.announce("") }
        announceChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func announce(_ note: String) {
        changedAt = ProcessInfo.processInfo.systemUptime
        log(L("網路換了%@，重新連線", note))
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// The interface used, its addresses and the gateways: what changes when the Mac joins another network.
    private static func route(of path: NWPath) -> String {
        guard let interface = path.availableInterfaces.first?.name else { return "" }
        var addresses: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            var item = list
            while let entry = item?.pointee {
                defer { item = entry.ifa_next }
                guard String(cString: entry.ifa_name) == interface, let address = entry.ifa_addr,
                      address.pointee.sa_family == UInt8(AF_INET) else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let text = String(cString: host)
                    // IPv4 only: temporary IPv6 addresses come and go on their own.
                    addresses.append(text)
                }
            }
            freeifaddrs(list)
        }
        let gateways = path.gateways.map { "\($0)" }
        return ([interface] + addresses.sorted() + gateways.sorted()).joined(separator: " ")
    }

    private func update(_ online: Bool) {
        let online = online && !pretendOffline
        guard online != isOnline else { return }
        isOnline = online
        log(online ? L("網路恢復") : L("網路中斷"))
        if online {
            NotificationCenter.default.post(name: Self.cameBack, object: nil)
        }
    }
}
