import Foundation
import Testing
@testable import Orc

@Suite struct AppSettingsTests {
    private func specs(_ json: String) throws -> [AppSettingSpec]? {
        AppSettingSpec.normalized(try JSONDecoder().decode([AppSettingSpec].self, from: Data(json.utf8)))
    }

    @Test func readsEveryKindAndFillsDefaults() throws {
        let list = try #require(try specs("""
        [{"id":"sound","title":"Sound","type":"toggle","default":true},
         {"id":"theme","title":"Theme","type":"choice","default":"light","options":[{"value":"dark","title":"Dark"},{"value":"light","title":"Light"}]},
         {"id":"limit","title":"Limit","type":"number","min":1,"max":12,"step":1,"default":50},
         {"id":"name","title":"Name","type":"text"}]
        """))
        #expect(list.count == 4)
        #expect(list[0].defaultValue == .bool(true))
        #expect(list[1].defaultValue == .string("light"))
        #expect(list[2].defaultValue == .number(12))
        #expect(list[3].defaultValue == .string(""))
    }

    @Test func dropsBadRows() throws {
        let list = try #require(try specs("""
        [{"id":"a b","title":"Bad id","type":"toggle"},
         {"id":"one","title":"Only one option","type":"choice","options":[{"value":"x","title":"X"}]},
         {"id":"ok","title":"Fine","type":"toggle"},
         {"id":"ok","title":"Duplicate","type":"toggle"},
         {"id":"blank","title":"  ","type":"toggle"}]
        """))
        #expect(list.map(\.id) == ["ok"])
    }

    @Test func coercesValuesToTheirType() throws {
        let list = try #require(try specs("""
        [{"id":"n","title":"N","type":"number","min":0,"max":10,"step":2,"default":0},
         {"id":"c","title":"C","type":"choice","default":"a","options":[{"value":"a","title":"A"},{"value":"b","title":"B"}]}]
        """))
        #expect(list[0].coerced(.number(7.2)) == .number(8))
        #expect(list[0].coerced(.number(99)) == .number(10))
        #expect(list[0].coerced(.string("x")) == nil)
        #expect(list[1].coerced(.string("b")) == .string("b"))
        #expect(list[1].coerced(.string("z")) == nil)
    }

    @Test func manifestKeepsSettingsAndValuesRoundTrip() throws {
        let manifest = RuntimeWebAppManifest(id: "t", name: "T",
            settings: [AppSettingSpec(id: "s", title: "S", type: .toggle, defaultValue: .bool(false))])
        let data = try JSONEncoder().encode(manifest)
        let back = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: data)
        #expect(back.settings?.first?.id == "s")
        #expect(AppSettingValue(json: true as NSNumber) == .bool(true))
        #expect(AppSettingValue(json: 3 as NSNumber) == .number(3))
        #expect(AppSettingValue(json: "x") == .string("x"))
    }
}
