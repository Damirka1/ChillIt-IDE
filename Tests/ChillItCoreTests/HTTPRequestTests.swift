@testable import ChillItCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

struct HTTPRequestTests {
    static let text = """
    @host = http://127.0.0.1
    @base = {{host}}:{{port}}

    ### All goods
    # a comment
    GET {{base}}/goods
      ?page=2
      &size=10 HTTP/1.1
    Accept: application/json

    ### Add
    // @name add
    POST {{base}}/goods
    Content-Type: application/json
    Authorization: Bearer {{token}}

    {
      "name": "чай",

      "id": "{{$uuid}}"
    }

    > {%
      client.test("x")
    %}

    ###
    https://example.com/a b
    """

    @Test func readsAFile() throws {
        let file = HTTPRequestFile(Self.text.components(separatedBy: "\n"))
        #expect(file.requests.map(\.name) == ["All goods", "add", ""])
        #expect(file.requests.map(\.method) == ["GET", "POST", "GET"])
        #expect(file.requests.map(\.line) == [5, 12, 27])
        #expect(file.request(at: 18)?.name == "add" && file.request(at: 2) == nil)
        #expect(file.requests[1].body.hasSuffix("\n}") && file.requests[1].body.contains("\n\n"))
        let values = ["port": "80", "token": "t"], here = URL(fileURLWithPath: "/")
        let first = try file.urlRequest(file.requests[0], environment: values, folder: here)
        #expect(first.url?.absoluteString == "http://127.0.0.1:80/goods?page=2&size=10")
        let second = try file.urlRequest(file.requests[1], environment: values, folder: here)
        #expect(second.value(forHTTPHeaderField: "Authorization") == "Bearer t" && second.httpMethod == "POST")
        #expect(throws: HTTPRequestError.self) { _ = try file.urlRequest(file.requests[1], environment: ["port": "80"], folder: here) }
        #expect(throws: HTTPRequestError.self) { _ = try HTTPRequestFile(["@a = {{a}}", "GET {{a}}"]).urlRequest(.init(line: 1, name: "", method: "GET", address: "{{a}}"), environment: [:], folder: here) }
    }

    @Test func readsEnvironments() {
        let found = HTTPRequestFile.environments([Data(#"{"dev":{"port":8080,"host":"x"}}"#.utf8), Data(#"{"dev":{"token":"s"}}"#.utf8)])
        #expect(found == ["dev": ["port": "8080", "host": "x", "token": "s"]])
    }

    @Test func formatsJSONWithoutChangingIt() {
        #expect(HTTPResponse.formatted(#"{"b":1.10,"a":[1,{"x":"a:{,}\""}],"e":{ },"f":[]}"#) == """
        {
          "b": 1.10,
          "a": [
            1,
            {
              "x": "a:{,}\\""
            }
          ],
          "e": {},
          "f": []
        }
        """)
    }
}
