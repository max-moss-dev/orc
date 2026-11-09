import Foundation
import Testing
@testable import Orc

struct ConnectorTests {
    private func manifest(_ connections: String) throws -> RuntimeWebAppManifest {
        let json = #"{"schemaVersion": 1, "id": "notes", "name": "Notes", "connections": \#(connections)}"#
        return try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(json.utf8))
    }

    @Test func manifestAcceptsNamesAndObjectsAndDropsUnknown() throws {
        let m = try manifest(#"["productive", {"id": "productive", "access": "write"}, "jira", {"id": "nope"}]"#)
        #expect(m.connections == [AppConnectionSpec(id: .productive, access: .read)])
        let w = try manifest(#"[{"id": "productive", "access": "write", "reason": "Import tasks"}]"#)
        #expect(w.connections?.first?.access == .write)
        #expect(w.connections?.first?.reason == "Import tasks")
        #expect(try manifest("[]").connections == nil)
        #expect(try manifest(#""bad""#).connections == nil)
    }

    @Test func readAccessAllowsOnlyGet() throws {
        try ConnectorPolicy.check(connector: .productive, access: .read, method: "GET", path: "/tasks", body: nil)
        #expect(throws: ConnectorPolicy.Denied.self) {
            try ConnectorPolicy.check(connector: .productive, access: .read, method: "POST", path: "/timers", body: [:])
        }
    }

    @Test func pathsMustBePlain() {
        for path in ["tasks", "/tasks/../people", "//evil.com/x", "/tasks?x=1", "/tasks#a", "/tasks/%2e%2e", "/a b"] {
            #expect(throws: ConnectorPolicy.Denied.self) {
                try ConnectorPolicy.check(connector: .productive, access: .write, method: "GET", path: path, body: nil)
            }
        }
    }

    @Test func productiveWritesAreNarrow() throws {
        let status: [String: Any] = ["data": ["type": "tasks", "id": "5", "relationships": ["workflow_status": ["data": ["type": "workflow_statuses", "id": "9"]]]]]
        try ConnectorPolicy.check(connector: .productive, access: .write, method: "PATCH", path: "/tasks/5", body: status)
        try ConnectorPolicy.check(connector: .productive, access: .write, method: "POST", path: "/time_entries", body: [:])
        try ConnectorPolicy.check(connector: .productive, access: .write, method: "PATCH", path: "/time_entries/12", body: [:])
        try ConnectorPolicy.check(connector: .productive, access: .write, method: "POST", path: "/timers", body: [:])
        try ConnectorPolicy.check(connector: .productive, access: .write, method: "PATCH", path: "/timers/3/stop", body: nil)

        let rename: [String: Any] = ["data": ["attributes": ["title": "x"], "relationships": ["workflow_status": [:]]]]
        let assign: [String: Any] = ["data": ["relationships": ["assignee": [:]]]]
        let denied: [(String, String, Any?)] = [
            ("PATCH", "/tasks/5", rename), ("PATCH", "/tasks/5", assign), ("PATCH", "/tasks/5", nil),
            ("DELETE", "/tasks/5", nil), ("DELETE", "/time_entries/1", nil), ("POST", "/tasks", [:]),
            ("PATCH", "/people/1", [:]), ("POST", "/invoices", [:]), ("PATCH", "/timers/abc/stop", nil),
            ("PUT", "/time_entries/1", [:]),
        ]
        for (method, path, body) in denied {
            #expect(throws: ConnectorPolicy.Denied.self) {
                try ConnectorPolicy.check(connector: .productive, access: .write, method: method, path: path, body: body)
            }
        }
    }

    @Test func queryItemsAreSortedAndFlattened() {
        let items = ConnectorPolicy.queryItems(["filter[assignee_id]": "7", "page[size]": 50, "include": ["project", "workflow_status"]])
        #expect(items.map(\.name) == ["filter[assignee_id]", "include", "page[size]"])
        #expect(items.map(\.value) == ["7", "project,workflow_status", "50"])
    }

    @Test func identityComesFromMembership() {
        let body = #"{"data":[{"id":"1","type":"organization_memberships","relationships":{"person":{"data":{"type":"people","id":"42"}},"organization":{"data":{"type":"organizations","id":"100"}}}}],"included":[{"id":"42","type":"people","attributes":{"first_name":"Ana","last_name":"Lee"}},{"id":"100","type":"organizations","attributes":{"name":"Contra"}}]}"#
        var account = ConnectorService.Account(token: "t", organizationID: "100", connectedAt: Date())
        ConnectorService.fillIdentity(&account, from: Data(body.utf8))
        #expect(account.personID == "42")
        #expect(account.personName == "Ana Lee")
        #expect(account.organizationName == "Contra")
    }
}
