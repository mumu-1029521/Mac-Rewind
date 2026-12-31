import Testing
import AppNetwork

@Test func netTopAssociatesOnlyConnectedSocketsWithTheirProcess() throws {
    let rows = try NetTop.parse("""
        ,interface,state,
        Orbit Helper.42,,,
        tcp6 ::1.58045<->::1.58046,lo0,Established,
        tcp6 ::1.58045<->*.*,lo0,Listen,
        tcp4 192.0.2.1:58043<->198.51.100.3:443,en0,Established,
        tcp4 192.0.2.1:58044<->198.51.100.3:443,en0,TimeWait,
        "Example, Inc.Helper.147",,,
        udp6 fe80::1%en0.61697<->fe80::2%en0.62118,en0,,
        udp4 192.0.2.1:57265<->203.0.113.1:58135,,,
        """)
    #expect(rows.map(\.pid) == [42, 42, 147, 147])
    #expect(rows.map(\.process) == ["Orbit Helper", "Orbit Helper", "Example, Inc.Helper", "Example, Inc.Helper"])
    #expect(rows.map(\.transport) == ["TCP", "TCP", "UDP", "UDP"])
    #expect(rows.map(\.interface) == ["lo0", "en0", "en0", ""])
    #expect(rows.map(\.localIP) == ["::1", "192.0.2.1", "fe80::1%en0", "192.0.2.1"])
    #expect(rows.map(\.localPort) == [58045, 58043, 61697, 57265])
    #expect(rows.map(\.peerIP) == ["::1", "198.51.100.3", "fe80::2%en0", "203.0.113.1"])
    #expect(rows.map(\.peerPort) == [58046, 443, 62118, 58135])
    #expect(rows.allSatisfy { $0.bytesIn == nil && $0.bytesOut == nil })
}

@Test func netTopReadsUnsignedSocketCountersByColumnWithoutChangingIdentity() throws {
    let rows = try NetTop.parse("""
        ,bytes_out,interface,unknown,state,bytes_in,
        Demo.77,98765,,,,54321,
        tcp4 192.0.2.1:45678<->198.51.100.1:443,0,en0,12,Established,4294967296,
        tcp4 192.0.2.1:45678<->198.51.100.1:443,987,en0,13,Established,18446744073709551615,
        udp4 192.0.2.1:45678<->198.51.100.1:443,43,en0,14,,12,
        """)
    #expect(rows.map(\.bytesIn) == [4294967296, UInt64.max, 12])
    #expect(rows.map(\.bytesOut) == [0, 987, 43])
    let legacy = SocketRow(pid: 77, process: "Demo", transport: "TCP", interface: "en0",
                           localIP: "192.0.2.1", localPort: 45678, peerIP: "198.51.100.1", peerPort: 443)
    #expect(rows.first == legacy)
    #expect(Set(rows + [legacy]).count == 2)
}

@Test func netTopKeepsSocketsWithUnavailableOrMalformedCounters() throws {
    let rows = try NetTop.parse("""
        ,interface,state,bytes_in,bytes_out,
        Demo.77,,,0,0,
        udp4 192.0.2.1:45678<->198.51.100.1:443,en0,,-1,2,
        udp4 192.0.2.1:45679<->198.51.100.1:443,en0,,18446744073709551616,1 MiB,
        udp4 192.0.2.1:45680<->198.51.100.1:443,en0,,0,
        udp4 192.0.2.1:45681<->198.51.100.1:443,en0,,
        """)
    #expect(rows.map(\.bytesIn) == [nil, nil, 0, nil])
    #expect(rows.map(\.bytesOut) == [2, nil, nil, nil])
}

@Test func netTopHandlesColumnOrderAndRejectsUnattributedOrInvalidPeers() throws {
    let rows = try NetTop.parse("""
        ,state,interface,
        tcp4 192.0.2.1:45678<->192.0.2.2:443,Established,en0,
        Demo.Main.77,,,
        tcp4 192.0.2.1:45678<->198.51.100.1:443,Established,utun2,
        udp4 192.0.2.1:45678<->*:*, ,en0,
        udp4 192.0.2.1:45678<->0.0.0.0:1234,,en0,
        udp6 ::1.45678<->::.1234,,lo0,
        udp6 ::1.45678<->fe80::1%bad/zone.1234,,lo0,
        udp4 192.0.2.1:45678<->example.test:443,,en0,
        udp4 192.0.2.1:45678<->192.0.2.2:65536,,en0,
        Missing PID,,,
        udp4 192.0.2.1:45678<->192.0.2.2:443,,en0,
        """)
    #expect(rows.map(\.pid) == [77])
    #expect(rows.first?.interface == "utun2")
    #expect(rows.first?.peerIP == "198.51.100.1")
}

@Test func netTopDistinguishesMissingColumnsFromNoConnections() throws {
    #expect(try NetTop.parse(",interface,state,\n").isEmpty)
    #expect(throws: (any Error).self) { try NetTop.parse("") }
    #expect(throws: (any Error).self) { try NetTop.parse(",state,\n") }
}
