import Foundation
import Testing
@testable import CloudShelf

@Suite struct ServerSetupTests {
    @Test func addressGetsHTTPSWhenItHasNoScheme() {
        #expect(ServerSetup.normalizedURL("example.ts.net:8765")?.absoluteString == "https://example.ts.net:8765")
        #expect(ServerSetup.normalizedURL("  http://127.0.0.1:8791/ ")?.absoluteString == "http://127.0.0.1:8791")
        #expect(ServerSetup.normalizedURL("https://shelf.example/base//")?.absoluteString == "https://shelf.example/base")
    }

    @Test func addressThatIsNotOneIsRefused() {
        #expect(ServerSetup.normalizedURL("") == nil)
        #expect(ServerSetup.normalizedURL("   ") == nil)
        #expect(ServerSetup.normalizedURL("ftp://example.com") == nil)
        #expect(ServerSetup.normalizedURL("http:// /") == nil)
    }

    /// Nothing listens on port 9 of this device, so the check fails without leaving it.
    @Test func unreachableServerSaysSo() async {
        let server = URL(string: "http://127.0.0.1:9")!
        let problem = await ServerSetup.checkError(server: server, token: "t")
        #expect(problem == "Couldn't reach http://127.0.0.1:9. Check the address and that the server is running.")
    }

    /// Android joins the saved address and the path as text, so an address with a path keeps it.
    @Test func everyCallKeepsThePathOfTheAddress() {
        let plain = APIClient(config: ServerConfig(baseURL: URL(string: "http://127.0.0.1:8791")!, token: "t"))
        #expect(plain.url("/api/v1/libraries").absoluteString == "http://127.0.0.1:8791/api/v1/libraries")
        let based = APIClient(config: ServerConfig(baseURL: ServerSetup.normalizedURL("https://host.example/shelf/")!, token: "t"))
        #expect(based.url("/api/v1/libraries").absoluteString == "https://host.example/shelf/api/v1/libraries")
        #expect(based.url("/api/v1/sync/records?after=7").absoluteString == "https://host.example/shelf/api/v1/sync/records?after=7")
        #expect(based.request(based.url("/api/v1/libraries")).value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    /// Android's `needsServerSetup`: an address without a token is not a server yet.
    @Test func setupShowsUntilThereIsAnAddressAndAToken() {
        let app = AppModel(loadSaved: false)
        #expect(app.needsServerSetup)
        app.apply(ServerConfig(baseURL: URL(string: "https://shelf.example")!, token: " \n"))
        #expect(app.isConfigured)
        #expect(app.needsServerSetup)
        app.apply(ServerConfig(baseURL: URL(string: "https://shelf.example")!, token: "secret"))
        #expect(!app.needsServerSetup)
    }

    @Test func aServerThatCannotBeReachedReadsAsOnAndroid() {
        #expect(AppModel.refreshMessage(URLError(.notConnectedToInternet)) == "Could not reach CloudShelf")
        #expect(AppModel.refreshMessage(URLError(.timedOut)) == "Could not reach CloudShelf")
        #expect(AppModel.refreshMessage(APIError.status(500, "")) == "CloudShelf returned HTTP 500")
    }

    @Test func dataFolderIsInApplicationSupport() {
        // The same sub-layout as the Mac: everything under Application Support/CloudShelf.
        #expect(ServerConfig.directory.path.hasSuffix("/Library/Application Support/CloudShelf"))
        #expect(OfflineStore.defaultRoot.path.hasSuffix("/Library/Application Support/CloudShelf/Offline"))
    }
}
