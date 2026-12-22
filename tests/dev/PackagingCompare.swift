import Foundation

/// Compare independently built Apps after each has passed verify-module-build.
/// Mach-O UUIDs/code signatures may depend on build paths; compare their shape,
/// symbols, linked libraries, SDK/minimum OS and entitlements instead of bytes.
@main enum PackagingCompare {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw BuildVerify.Failure(description:"Usage: compare BASELINE.app CANDIDATE.app") }
        let a = URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
        let b = URL(fileURLWithPath:CommandLine.arguments[2]).standardizedFileURL
        func inventory(_ root:URL) throws -> [String:URL] { Dictionary(uniqueKeysWithValues:try BuildVerify.walk(root).filter { !BuildVerify.relative($0,root).hasPrefix("Contents/_CodeSignature/") }.map { (BuildVerify.relative($0,root),$0) }) }
        let left = try inventory(a), right = try inventory(b)
        try BuildVerify.check(Set(left.keys) == Set(right.keys), "Archive inventories differ: \(Set(left.keys).symmetricDifference(Set(right.keys)))")
        for relative in left.keys.sorted() {
            let x = left[relative]!, y = right[relative]!, xa = try BuildVerify.attrs(x), ya = try BuildVerify.attrs(y)
            try BuildVerify.check(xa[.type] as? FileAttributeType == ya[.type] as? FileAttributeType && xa[.posixPermissions] as? NSNumber == ya[.posixPermissions] as? NSNumber, "Path type/mode differs: \(relative)")
            guard xa[.type] as? FileAttributeType == .typeRegular else { continue }
            let xs = try BuildVerify.machoShape(x), ys = try BuildVerify.machoShape(y)
            if let xs, let ys {
                try BuildVerify.check(xs.0 == ys.0 && xs.1 == ys.1, "Mach-O shape differs: \(relative)")
                func metadata(_ path:URL) throws -> [String] {
                    let arches = String(decoding:try BuildVerify.runTool(["xcrun","lipo","-archs",path.path]).0,as:UTF8.self).split(whereSeparator:\.isWhitespace).map(String.init).sorted()
                    var result = arches
                    for arch in arches {
                        for args in [["xcrun","nm","-arch",arch,"-gUj"], ["xcrun","otool","-arch",arch,"-L"], ["xcrun","vtool","-arch",arch,"-show-build"]] {
                            let text = String(decoding:try BuildVerify.runTool(args + [path.path]).0,as:UTF8.self)
                            let normalized = text.replacingOccurrences(of:path.path,with:"<image>")
                                .replacingOccurrences(of:#"(?m)\t/[^\n]*/mgt-build\.[^/]+/([^\n ]+)(?= \(compatibility version)"#,with:"\t<staging>/$1",options:.regularExpression)
                                .split(separator:"\n").map(String.init)
                            result += args[1] == "nm" ? normalized.sorted() : normalized
                        }
                        let (out,err) = try BuildVerify.runTool(["codesign","--display","--verbose=2","--architecture",arch,"--entitlements","-","--xml",path.path])
                        result += String(decoding:err,as:UTF8.self).split(separator:"\n").filter { $0.hasPrefix("Identifier=") }.map {
                            let identity = String($0)
                            return path.pathExtension == "dylib" ? identity.replacingOccurrences(of: "-55554944[a-f0-9]{32}$", with: "-<UUID>", options: .regularExpression) : identity
                        }
                        result.append(out.isEmpty ? "" : (try BuildVerify.dictionary(PropertyListSerialization.propertyList(from:out,format:nil)) as NSDictionary).description)
                    }
                    return result
                }
                try BuildVerify.check(try metadata(x) == metadata(y),"Mach-O metadata differs: \(relative)")
            } else {
                try BuildVerify.check(xs == nil && ys == nil,"Mach-O kind differs: \(relative)")
                if x.pathExtension == "plist" {
                    func normalizedPlist(_ path: URL) throws -> NSDictionary {
                        var value = try BuildVerify.plist(path) as! [String: Any]
                        if relative == "Contents/Info.plist", var identity = value["MGTBuildIdentity"] as? [String: Any] {
                            let revision = identity["sourceRevision"] as? String ?? ""
                            try BuildVerify.check(revision.range(of: "^(unknown|[a-f0-9]{40}|[a-f0-9]{64})$", options: .regularExpression) != nil, "Invalid source revision")
                            identity["sourceRevision"] = "<revision>"; value["MGTBuildIdentity"] = identity
                        }
                        return value as NSDictionary
                    }
                    try BuildVerify.check(try normalizedPlist(x) == normalizedPlist(y),"Plist differs: \(relative)")
                }
                else { try BuildVerify.equalFile(x,y) }
            }
        }
        print("PASS package equivalence: \(left.count) paths: \(b.lastPathComponent)")
    }
}
