import Testing
import Collectors
import RewindCore

@Test func projectedProxyNeverStoresCredentials() {
    let proxy = NetworkReader.project(["HTTPEnable": 1, "HTTPProxy": "user:secret@proxy.example",
                                       "HTTPPort": 80, "HTTPUser": "private", "ProxyAutoConfigEnable": 1,
                                       "ProxyAutoConfigURLString": "https://hidden.example/?token=secret"],
                                      active: true)
    #expect(proxy.http.host == nil)
    #expect(proxy.access != .plain)
    #expect(proxy.pac)
}

@Test func systemProxySchemaRecognizesManualAndRejectsUnsupportedSettings() {
    let manual = NetworkReader.project(["HTTPEnable": 0, "HTTPProxy": "example.test", "HTTPPort": 8000,
                                         "HTTPSEnable": 1, "HTTPSProxy": "secure.example", "HTTPSPort": 8443,
                                         "ExceptionsList": ["*.example"]], active: true)
    #expect(manual.restorable)
    #expect(manual.http == Endpoint(false, "example.test", 8000))
    #expect(manual.https == Endpoint(true, "secure.example", 8443))
    #expect(!NetworkReader.project(["UnknownSetting": 1], active: true).restorable)
    #expect(!NetworkReader.project(["ProxyAutoDiscoveryEnable": 1], active: true).restorable)
    #expect(!NetworkReader.project(["HTTPUser": "demo"], active: true).restorable)
    #expect(!NetworkReader.project(["HTTPEnable": 3], active: true).restorable)
}
