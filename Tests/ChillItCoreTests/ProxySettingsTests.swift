import Foundation
import Testing
@testable import ChillItCore

struct ProxySettingsTests {
    @Test func formatsManualHttpAndSocks5ProxyURLs() {
        var http = ProxySettings(mode: .manual, scheme: .http, host: "http://proxy.corp.local/", port: 3128)
        http.normalize()
        #expect(http.host == "proxy.corp.local")
        #expect(http.proxyURL() == "http://proxy.corp.local:3128")

        var auth = ProxySettings(mode: .manual, scheme: .socks5, host: "10.0.0.5", port: 1080, username: "user@corp")
        auth.normalize()
        #expect(auth.proxyURL(password: "p@ss:1") == "socks5h://user%40corp:p%40ss%3A1@10.0.0.5:1080")

        let direct = ProxySettings(mode: .direct, host: "proxy.corp.local", port: 8080)
        #expect(direct.proxyURL() == nil)
    }

    @Test func editorSettingsPersistsProxySettings() {
        var settings = EditorSettings()
        settings.proxy = ProxySettings(mode: .manual, scheme: .http, host: "proxy.internal", port: 8888,
                                       username: "damir", bypass: "localhost, .corp.local")
        let decoded = EditorSettings.load(from: settings.encoded())
        #expect(decoded.proxy == settings.proxy)
        #expect(decoded.proxy.bypassList == ["localhost", ".corp.local"])
    }
}
