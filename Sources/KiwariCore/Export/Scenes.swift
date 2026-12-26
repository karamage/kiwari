import Foundation

private extension Data {
    mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func f32(_ v: Double) { Swift.withUnsafeBytes(of: Float(v).bitPattern.littleEndian) { append(contentsOf: $0) } }
    mutating func pad(_ n: Int, _ byte: UInt8 = 0) { while count % n != 0 { append(byte) } }
}

/// glTF 2.0 binary. Metres, Y up, one node per building element with its id and source in `extras`.
public enum GLBExporter {
    public static func export(_ c: Compiled, options: SolidOptions = SolidOptions()) -> Data {
        var bin = Data()
        var views: [[String: Any]] = [], accessors: [[String: Any]] = [], meshes: [[String: Any]] = [], nodes: [[String: Any]] = [], materials: [[String: Any]] = []
        var materialIndex: [String: Int] = [:]
        func accessor(_ v: [Vec3], bounds: Bool) -> Int {
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": v.count * 12, "target": 34962])
            var a: [String: Any] = ["bufferView": views.count - 1, "componentType": 5126, "count": v.count, "type": "VEC3"]
            for p in v { bin.f32(p.x); bin.f32(p.y); bin.f32(p.z) }
            if bounds {
                func f(_ k: (Vec3) -> Double, _ pick: ([Double]) -> Double?) -> Double { Double(Float(pick(v.map(k)) ?? 0)) }
                a["min"] = [f({ $0.x }, { $0.min() }), f({ $0.y }, { $0.min() }), f({ $0.z }, { $0.min() })]
                a["max"] = [f({ $0.x }, { $0.max() }), f({ $0.y }, { $0.max() }), f({ $0.z }, { $0.max() })]
            }
            accessors.append(a)
            return accessors.count - 1
        }
        for e in c.solids(options) {
            var prims: [[String: Any]] = []
            for part in e.parts {
                if materialIndex[part.material] == nil {
                    let m = Material.named(part.material)
                    func lin(_ v: Double) -> Double { pow(v, 2.2) }
                    var d: [String: Any] = ["name": m.name, "pbrMetallicRoughness": ["baseColorFactor": [lin(m.color.r), lin(m.color.g), lin(m.color.b), m.alpha], "metallicFactor": 0, "roughnessFactor": m.roughness]]
                    if m.alpha < 1 { d["alphaMode"] = "BLEND"; d["doubleSided"] = true }
                    materialIndex[part.material] = materials.count
                    materials.append(d)
                }
                let pos = part.mesh.positions.map { Vec3($0.x / 1000, $0.z / 1000, -$0.y / 1000) }
                let nor = part.mesh.normals.flatMap { n in [Vec3](repeating: Vec3(n.x, n.z, -n.y), count: 3) }
                prims.append(["attributes": ["POSITION": accessor(pos, bounds: true), "NORMAL": accessor(nor, bounds: false)], "material": materialIndex[part.material]!])
            }
            meshes.append(["name": e.id, "primitives": prims])
            nodes.append(["name": e.id, "mesh": meshes.count - 1, "extras": ["kind": e.kind.rawValue, "level": e.level, "source": c.document[e.id]?.source ?? ""]])
        }
        var root: [String: Any] = ["asset": ["version": "2.0", "generator": "Kiwari \(kiwariVersion)"], "scene": 0,
                                   "scenes": [["name": c.building.title, "nodes": Array(nodes.indices)] as [String: Any]]]
        if !nodes.isEmpty {
            root["nodes"] = nodes; root["meshes"] = meshes; root["materials"] = materials; root["accessors"] = accessors; root["bufferViews"] = views; root["buffers"] = [["byteLength": bin.count]]
        } else { root["scenes"] = [["name": c.building.title]] }
        var json = (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data("{}".utf8)
        json.pad(4, 0x20); bin.pad(4)
        var out = Data()
        out.u32(0x46546C67); out.u32(2); out.u32(UInt32(12 + 8 + json.count + (bin.isEmpty ? 0 : 8 + bin.count)))
        out.u32(UInt32(json.count)); out.u32(0x4E4F534A); out.append(json)
        if !bin.isEmpty { out.u32(UInt32(bin.count)); out.u32(0x004E4942); out.append(bin) }
        return out
    }
}

/// USDZ for Quick Look and AR on iPhone and iPad.
public enum USDZExporter {
    public static func usda(_ c: Compiled, options: SolidOptions = SolidOptions()) -> String {
        func n(_ v: Double) -> String { Expr.format(v.rounded(4)) }
        func safe(_ s: String) -> String { let r = s.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) ? String($0) : String(format: "_%X", $0.value) }.joined(); return "E_" + r }
        var used = Set<String>(), body = ""
        for e in c.solids(options) {
            for (i, p) in e.parts.enumerated() {
                used.insert(p.material)
                let m = p.mesh, tri = m.positions.count / 3
                body += "    def Mesh \"\(safe(e.id))_\(i)\" (prepend apiSchemas = [\"MaterialBindingAPI\"])\n    {\n"
                body += "        uniform token subdivisionScheme = \"none\"\n        uniform bool doubleSided = 1\n"
                body += "        int[] faceVertexCounts = [" + [String](repeating: "3", count: tri).joined(separator: ",") + "]\n"
                body += "        int[] faceVertexIndices = [" + (0..<m.positions.count).map(String.init).joined(separator: ",") + "]\n"
                body += "        point3f[] points = [" + m.positions.map { "(\(n($0.x / 1000)),\(n($0.z / 1000)),\(n(-$0.y / 1000)))" }.joined(separator: ",") + "]\n"
                body += "        normal3f[] normals = [" + m.normals.map { "(\(n($0.x)),\(n($0.z)),\(n(-$0.y)))" }.joined(separator: ",") + "] (interpolation = \"uniform\")\n"
                body += "        rel material:binding = </Building/Materials/\(p.material)>\n    }\n"
            }
        }
        var mats = "    def Scope \"Materials\"\n    {\n"
        for name in used.sorted() {
            let m = Material.named(name), col = [m.color.r, m.color.g, m.color.b].map { n(pow($0, 2.2)) }.joined(separator: ",")
            mats += """
                    def Material "\(name)"
                    {
                        token outputs:surface.connect = </Building/Materials/\(name)/Shader.outputs:surface>
                        def Shader "Shader"
                        {
                            uniform token info:id = "UsdPreviewSurface"
                            color3f inputs:diffuseColor = (\(col))
                            float inputs:roughness = \(n(m.roughness))
                            float inputs:opacity = \(n(m.alpha))
                            token outputs:surface
                        }
                    }

            """
        }
        return "#usda 1.0\n(\n    defaultPrim = \"Building\"\n    metersPerUnit = 1\n    upAxis = \"Y\"\n)\n\ndef Xform \"Building\"\n{\n" + mats + "    }\n" + body + "}\n"
    }

    /// USDZ is a zip with stored entries whose data starts on 64-byte boundaries.
    public static func export(_ c: Compiled, options: SolidOptions = SolidOptions()) -> Data {
        let content = Data(usda(c, options: options).utf8), name = Data("building.usda".utf8)
        let crc = crc32(content), size = UInt32(content.count)
        let extra = (64 - (30 + name.count + 4) % 64) % 64
        func fields(_ d: inout Data) { d.u16(0); d.u16(0); d.u16(0); d.u16(0x21); d.u32(crc); d.u32(size); d.u32(size); d.u16(UInt16(name.count)) }
        var z = Data()
        z.u32(0x04034b50); z.u16(20); fields(&z); z.u16(UInt16(extra + 4)); z.append(name)
        z.u16(0x1986); z.u16(UInt16(extra)); z.append(Data(count: extra)); z.append(content)
        let central = z.count
        z.u32(0x02014b50); z.u16(20); z.u16(20); fields(&z); z.u16(0); z.u16(0); z.u16(0); z.u16(0); z.u32(0); z.u32(0); z.append(name)
        let length = z.count - central
        z.u32(0x06054b50); z.u16(0); z.u16(0); z.u16(1); z.u16(1); z.u32(UInt32(length)); z.u32(UInt32(central)); z.u16(0)
        return z
    }
    private static func crc32(_ d: Data) -> UInt32 {
        let table = (0..<256).map { i -> UInt32 in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 } }
        return ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 255)] ^ ($0 >> 8) }
    }
}
