@testable import ChillItCore
import Foundation
import Testing

struct DotnetLaunchSettingsTests {
    @Test
    func parsesProfilesInFileOrderWithBOMAndComments() {
        let text = """
        \u{FEFF}{
          // comment
          "profiles": {
            "https": {
              "commandName": "Project",
              "launchBrowser": true,
              "launchUrl": "swagger",
              "applicationUrl": "https://localhost:7077;http://localhost:5109",
              "commandLineArgs": "--seed \\"two words\\" -v",
              "environmentVariables": { "ASPNETCORE_ENVIRONMENT": "Development" }
            },
            /* IIS */
            "IIS Express": { "commandName": "IISExpress" },
            "http": { "commandName": "Project", "applicationUrl": "http://localhost:5109" }
          }
        }
        """
        let profiles = DotnetLaunchSettings.parse(Data(text.utf8))
        #expect(profiles.map(\.name) == ["https", "IIS Express", "http"])
        let https = profiles[0]
        #expect(https.runsWithDotnetRun)
        #expect(!profiles[1].runsWithDotnetRun)
        #expect(https.arguments == ["--seed", "two words", "-v"])
        #expect(https.browserURL == "https://localhost:7077/swagger")
        #expect(https.effectiveEnvironment["ASPNETCORE_ENVIRONMENT"] == "Development")
        #expect(https.effectiveEnvironment["ASPNETCORE_URLS"] == "https://localhost:7077;http://localhost:5109")
        #expect(https.effectiveEnvironment["DOTNET_LAUNCH_PROFILE"] == "https")
    }

    @Test
    func findsSettingsNextToProjectFile() {
        let project = URL(fileURLWithPath: "/repo/App/App.csproj")
        #expect(DotnetLaunchSettings.file(forProject: project).path.hasSuffix("App/Properties/launchSettings.json"))
    }
}
