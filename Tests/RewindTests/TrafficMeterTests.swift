import Testing
@testable import AppNetwork

private func apps(_ values: [(Int, UInt64, UInt64)]) -> [ApplicationConnections] {
    let sockets = values.map { port, received, sent in
        SocketRow(pid: 21, process: "Helper", transport: "TCP", interface: "en0", localIP: "192.0.2.1",
                  localPort: port, peerIP: "192.0.2.2", peerPort: 443, bytesIn: received, bytesOut: sent)
    }
    return ConnectionReport(sockets: sockets, proxies: SystemProxies([:]), interfaces: [:],
                            applications: [20: "Demo"], owners: [21: 20]).apps
}

@Test func trafficDoesNotCountEarlierBytesOrClosedConnectionsTwice() {
    var meter = TrafficMeter()
    meter.record(apps([(101, 800, 300), (102, 90, 20)]), at: 10)
    #expect(meter[20]?.download == nil)
    meter.record(apps([(101, 880, 340), (102, 110, 30), (103, 900, 500)]), at: 12)
    #expect(meter[20]?.download == 50)
    #expect(meter[20]?.upload == 25)
    meter.record(apps([(101, 980, 390)]), at: 16)
    #expect(meter[20]?.download == 25)
    #expect(meter[20]?.received == 200)
    #expect(meter[20]?.sent == 100)
    meter.record(apps([]), at: 18)
    #expect(meter[20]?.received == 200)
    #expect(meter[20]?.upload == nil)
}

@Test func trafficRestartsOnDecreasingCountersAndMissingSockets() {
    var meter = TrafficMeter()
    meter.record(apps([(101, .max, 100)]), at: 1)
    meter.record(apps([(101, 2, 1)]), at: 2)
    #expect(meter[20]?.received == 0)
    meter.record(apps([]), at: 3)
    meter.record(apps([(101, 600, 300)]), at: 4)
    #expect(meter[20]?.upload == nil)
    meter.record(apps([(101, 600, 300)]), at: 5)
    #expect(meter[20]?.speed == 0)
    #expect(meter[20]?.sent == 0)
}
