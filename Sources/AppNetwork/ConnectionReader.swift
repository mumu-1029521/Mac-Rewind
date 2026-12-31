import AppKit
import Security
import SystemConfiguration

package enum ConnectionReader {
    static func historySample(demo: Bool) throws -> (apps: [ApplicationConnections], identifiers: [Int32: String],
                                                     starts: [Int32: UInt64]) {
        let began = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        let apps = try read(demo: demo).apps.filter { $0.isApplication && !$0.connections.isEmpty }
        var identifiers = [Int32: String]()
        var starts = [Int32: UInt64]()
        for app in apps {
            if demo {
                identifiers[app.id] = "org.example.app\(app.id)"
            } else {
                guard let running = NSRunningApplication(processIdentifier: app.id), !running.isTerminated,
                      running.localizedName == app.name, let id = running.bundleIdentifier else { continue }
                identifiers[app.id] = id
            }
            // Discard PIDs that were recycled during sampling, including embedded helpers.
            for pid in Set(app.connections.map(\.socket.pid)).union([app.id]) {
                if demo { starts[pid] = 1; continue }
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
                let started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
                if started > 0 && started <= began { starts[pid] = started }
            }
        }
        return (apps, identifiers, starts)
    }

    package static func read(demo: Bool) throws -> ConnectionReport {
        if demo { return try sample() }
        let rows = try NetTop.read()
        let proxies = SystemProxies(SCDynamicStoreCopyProxies(nil) as NSDictionary?)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 }
        var names = [Int32: String]()
        for app in apps { names[app.processIdentifier] = app.localizedName }

        // An embedded helper belongs to an app only when the enclosing bundle is unambiguous.
        var owners = [Int32: Int32]()
        for pid in Set(rows.map(\.pid)) where names[pid] == nil {
            guard let path = bundlePath(pid) else { continue }
            let matches = apps.filter { app in
                guard let bundle = app.bundleURL?.path else { return false }
                return path.hasPrefix(bundle + "/Contents/")
            }
            if matches.count == 1 { owners[pid] = matches[0].processIdentifier }
        }

        var interfaces = [String: String]()
        for device in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let name = SCNetworkInterfaceGetBSDName(device) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(device) as String? else { continue }
            if type == kSCNetworkInterfaceTypeIEEE80211 as String { interfaces[name] = "Wi-Fi" }
            if type == kSCNetworkInterfaceTypeEthernet as String { interfaces[name] = "以太网" }
        }
        return ConnectionReport(sockets: rows, proxies: proxies, interfaces: interfaces,
                                applications: names, owners: owners)
    }

    private static func bundlePath(_ pid: Int32) -> String? {
        if let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path { return path }
        // Some helper processes are not registered with the workspace.
        var guest: SecCode?
        var code: SecStaticCode?
        var url: CFURL?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              SecCodeCopyPath(code, [], &url) == errSecSuccess, let url else { return nil }
        return (url as URL).path
    }

    private static func sample() throws -> ConnectionReport {
        let tick = UInt64(ProcessInfo.processInfo.systemUptime * 1_000)
        let rows = try NetTop.parse("""
        ,interface,state,bytes_in,bytes_out,
        Orbit Browser.101,,,
        tcp4 127.0.0.1:58230<->127.0.0.1:7890,lo0,Established,\(tick * 820),\(tick * 20),
        tcp4 192.0.2.8:53883<->203.0.113.25:443,en0,Established,\(tick * 240),\(tick * 14),
        Orbit Helper.102,,,
        udp4 192.0.2.8:51032<->192.0.2.53:53,en0,,\(tick / 4),\(tick / 8),
        tcp6 2001:db8:10::2.50630<->2001:db8:10::42.443,utun3,Established,\(tick * 1420),\(tick * 91),
        Tide Mail.103,,,
        tcp4 192.0.2.8:52349<->198.51.100.28:1080,en0,Established,\(tick * 36),\(tick * 8),
        Tide Relay.104,,,
        tcp4 127.0.0.1:7890<->127.0.0.1:58230,lo0,Established,\(tick * 20),\(tick * 820),
        tcp4 192.0.2.8:52109<->198.51.100.11:443,en0,Established,\(tick * 820),\(tick * 20),
        SyncAgent.105,,,
        udp4 192.0.2.8:52341<->203.0.113.33:443,utun3,,\(tick * 3),\(tick * 10),
        """)
        let proxies = SystemProxies([
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890,
            "SOCKSEnable": 1, "SOCKSProxy": "198.51.100.28", "SOCKSPort": 1080
        ])
        return ConnectionReport(sockets: rows, proxies: proxies, interfaces: ["en0": "Wi-Fi"],
                                applications: [101: "Orbit Browser", 103: "Tide Mail", 104: "Tide Relay", 106: "Orbit Notes"],
                                owners: [102: 101])
    }
}
