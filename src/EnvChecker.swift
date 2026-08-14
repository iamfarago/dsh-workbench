import Foundation

// MARK: - 环境检查（Node.js / @deepseek-ai/dsh）

struct NodeInfo {
    var found: Bool
    var version: String?      // "24.14.1"
    var major: Int?
    var minor: Int?
    var path: String?         // node 可执行文件路径
    var source: String        // "custom" | "path" | "none" | "custom-invalid"
}

struct DshInfo {
    var found: Bool
    var location: String      // "path" | "global" | "npx-cache" | "none"
    var message: String
}

struct EnvState {
    var node: NodeInfo
    var nodeCandidates: [NodeInfo]   // 检测到的所有 node 候选（多版本管理 / 常见安装位置）
    var dsh: DshInfo
    var brewAvailable: Bool
    var minNodeMajor: Int
    var minNodeMinor: Int
    /// 是否满足版本要求：不低于 24.14
    var nodeOK: Bool {
        guard node.found, let major = node.major else { return false }
        if major > minNodeMajor { return true }
        if major < minNodeMajor { return false }
        return (node.minor ?? 0) >= minNodeMinor
    }
}

enum EnvChecker {

    /// Node.js 最低版本要求：24.14（用户明确要求不低于 24.14）
    static let minNodeMajor = 24
    static let minNodeMinor = 14

    // MARK: - 通用

    /// 构造尽可能完整的 PATH（Finder 启动的 App 默认 PATH 很精简，
    /// 这里扫描 Homebrew / nvm / fnm / volta / asdf / conda 等常见安装位置）
    static func buildEnvironment(extraPath: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs: [String] = []
        if let extra = extraPath, !extra.isEmpty {
            dirs.append((extra as NSString).expandingTildeInPath)
        }
        if let existing = env["PATH"] { dirs.append(existing) }

        func addIfExists(_ p: String) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { dirs.append(p) }
        }

        addIfExists("/opt/homebrew/bin")
        addIfExists("/usr/local/bin")
        addIfExists(home + "/bin")
        addIfExists(home + "/.local/bin")
        addIfExists(home + "/.volta/bin")
        addIfExists(home + "/.asdf/shims")
        addIfExists(home + "/Library/pnpm/bin")

        let versionRoots = [
            home + "/.nvm/versions/node",
            home + "/.local/share/fnm/node-versions",
            home + "/Library/Application Support/fnm/node-versions",
        ]
        for root in versionRoots {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: root) {
                for e in entries.filter({ $0.hasPrefix("v") }).sorted(by: >) {
                    addIfExists(root + "/" + e + "/bin")
                    addIfExists(root + "/" + e + "/installation/bin")
                }
            }
        }
        for root in ["anaconda3", "miniconda3", "miniforge3", "mambaforge"] {
            let base = home + "/" + root
            addIfExists(base + "/bin")
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: base + "/envs") {
                for e in entries.sorted() { addIfExists(base + "/envs/" + e + "/bin") }
            }
        }

        env["PATH"] = dirs.joined(separator: ":")
        return env
    }

    /// 运行命令并捕获输出（带超时）
    static func runWithTimeout(_ executable: String, args: [String], env: [String: String]? = nil, timeout: TimeInterval = 5) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        if let env { p.environment = env }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let sem = DispatchSemaphore(value: 0)
        var out = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { out.append(d) }
        }
        p.terminationHandler = { _ in sem.signal() }
        do { try p.run() } catch { return nil }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            p.waitUntilExit()
            return String(data: out, encoding: .utf8)
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        return String(data: out, encoding: .utf8)
    }

    /// 在 PATH 中查找命令的绝对路径
    static func commandInPath(_ cmd: String, env: [String: String]) -> String? {
        let out = runWithTimeout("/usr/bin/env", args: ["bash", "-c", "command -v \(cmd)"], env: env, timeout: 5)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false) ? out : nil
    }

    // MARK: - 版本解析

    static func nodeVersion(_ path: String) -> String? {
        guard let out = runWithTimeout(path, args: ["--version"], timeout: 5) else { return nil }
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = t.split(separator: " ").first.map(String.init) ?? t
        return first.hasPrefix("v") ? String(first.dropFirst()) : first
    }

    static func parseMajor(_ version: String) -> Int? {
        Int(version.split(separator: ".").first.map(String.init) ?? "")
    }

    static func parseMinor(_ version: String) -> Int? {
        let parts = version.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        return Int(parts[1])
    }

    // MARK: - Node.js 检查

    /// 收集 PATH 中所有能找到的 node（用于展示多版本候选）
    static func collectNodeCandidates() -> [NodeInfo] {
        let env = buildEnvironment()
        var seen = Set<String>()
        var candidates: [NodeInfo] = []
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            let nodePath = (dir as NSString).appendingPathComponent("node")
            guard !seen.contains(nodePath),
                  FileManager.default.isExecutableFile(atPath: nodePath) else { continue }
            seen.insert(nodePath)
            if let v = nodeVersion(nodePath) {
                candidates.append(NodeInfo(found: true, version: v,
                                           major: parseMajor(v), minor: parseMinor(v),
                                           path: nodePath, source: "path"))
            }
        }
        return candidates
    }

    static func checkNode(extraPath: String?) -> (node: NodeInfo, candidates: [NodeInfo]) {
        var candidates = collectNodeCandidates()
        if let ep = extraPath, !ep.isEmpty {
            let expanded = (ep as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                let nodePath = expanded + "/node"
                if FileManager.default.isExecutableFile(atPath: nodePath) {
                    let v = nodeVersion(nodePath)
                    let info = NodeInfo(found: true, version: v,
                                        major: v.flatMap(parseMajor), minor: v.flatMap(parseMinor),
                                        path: nodePath, source: "custom")
                    candidates.insert(info, at: 0)
                    return (info, candidates)
                }
                return (NodeInfo(found: false, version: nil, major: nil, minor: nil, path: nil, source: "custom-invalid"), candidates)
            }
            if FileManager.default.isExecutableFile(atPath: expanded) {
                let v = nodeVersion(expanded)
                let info = NodeInfo(found: true, version: v,
                                    major: v.flatMap(parseMajor), minor: v.flatMap(parseMinor),
                                    path: expanded, source: "custom")
                candidates.insert(info, at: 0)
                return (info, candidates)
            }
            return (NodeInfo(found: false, version: nil, major: nil, minor: nil, path: nil, source: "custom-invalid"), candidates)
        }
        if let first = candidates.first {
            return (first, candidates)
        }
        return (NodeInfo(found: false, version: nil, major: nil, minor: nil, path: nil, source: "none"), candidates)
    }

    // MARK: - @deepseek-ai/dsh 检查

    static func checkDsh() -> DshInfo {
        let env = buildEnvironment()
        if let p = commandInPath("dsh", env: env) {
            return DshInfo(found: true, location: "path", message: "已安装：\(p)")
        }
        if let out = runWithTimeout("/usr/bin/env", args: ["npm", "ls", "-g", "@deepseek-ai/dsh", "--depth=0"], env: env, timeout: 20),
           out.contains("@deepseek-ai/dsh") {
            return DshInfo(found: true, location: "global", message: "已通过 npm 全局安装")
        }
        if let out = runWithTimeout("/usr/bin/env", args: ["npx", "--no-install", "-y", "@deepseek-ai/dsh", "--version"], env: env, timeout: 20),
           !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return DshInfo(found: true, location: "npx-cache", message: "npx 缓存可用，无需重新下载")
        }
        return DshInfo(found: false, location: "none", message: "未检测到，首次启动时 npx 将自动下载安装（需要网络）")
    }

    // MARK: - 综合检查

    static func runChecks() -> EnvState {
        let (node, candidates) = checkNode(extraPath: Config.loaded.extraPath)
        let dsh = checkDsh()
        let brew = commandInPath("brew", env: buildEnvironment()) != nil
        return EnvState(node: node, nodeCandidates: candidates, dsh: dsh,
                        brewAvailable: brew, minNodeMajor: minNodeMajor, minNodeMinor: minNodeMinor)
    }

    // MARK: - 手动路径验证

    /// 验证用户输入的 node 位置（目录 / 可执行文件 / PATH 风格字符串）
    static func validateNodePath(_ raw: String) -> (ok: Bool, version: String?, major: Int?, path: String?, error: String?) {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        input = (input as NSString).expandingTildeInPath
        input = input.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !input.isEmpty else { return (false, nil, nil, nil, "路径为空") }

        var candidates: [String] = []
        if input.contains(":") {
            for seg in input.split(separator: ":") {
                var s = String(seg).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                s = (s as NSString).expandingTildeInPath
                candidates.append(s + "/node")
                candidates.append(s)
            }
        } else {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: input, isDirectory: &isDir), isDir.boolValue {
                candidates.append(input + "/node")
            } else {
                candidates.append(input)
            }
        }
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            if let v = nodeVersion(c) {
                return (true, v, parseMajor(v), c, nil)
            }
        }
        return (false, nil, nil, nil, "在指定位置未找到可用的 node。请输入 node 所在目录（如 ~/anaconda3/envs/nodejs24.14/bin）或 node 可执行文件的完整路径。")
    }

    /// 保存用户指定的 node 目录到配置文件（文件则取其所在目录）
    static func saveExtraPath(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        let toSave: String
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), !isDir.boolValue {
            toSave = (expanded as NSString).deletingLastPathComponent
        } else {
            toSave = expanded
        }
        var dict: [String: Any] = [:]
        if let data = try? Data(contentsOf: Config.configFileURL),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            dict = obj
        }
        dict["extraPath"] = toSave
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            try? data.write(to: Config.configFileURL)
            dshLog("已保存 node 目录到配置：\(toSave)")
        }
    }

    // MARK: - 安装 Node.js

    static func isBrewAvailable() -> Bool {
        commandInPath("brew", env: buildEnvironment()) != nil
    }

    /// 通过 Homebrew 安装 node（后台执行，输出进日志）
    static func installNodeViaBrew(env: [String: String],
                                   progress: @escaping (String) -> Void,
                                   completion: @escaping (Bool, String) -> Void) {
        guard let brew = commandInPath("brew", env: env) else {
            completion(false, "未找到 Homebrew")
            return
        }
        progress("使用 Homebrew 安装 node，可能需要几分钟…")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: brew)
        p.arguments = ["install", "node"]
        p.environment = env
        if let h = try? FileHandle(forWritingTo: Config.logFileURL) {
            h.seekToEndOfFile()
            p.standardOutput = h
            p.standardError = h
        }
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            completion(ok, ok ? "node 安装完成" : "node 安装失败（exit \(proc.terminationStatus)），请查看日志")
        }
        do { try p.run() } catch { completion(false, "启动 brew 失败：\(error.localizedDescription)") }
    }

    /// 获取最新的 Node.js LTS 版本号（如 "24.7.0"）
    static func latestLtsVersion() -> String? {
        guard let url = URL(string: "https://nodejs.org/dist/index.json") else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var result: String?
        let task = URLSession.shared.dataTask(with: url) { data, _, _ in
            defer { sem.signal() }
            guard let data = data,
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
            for item in arr {
                if let lts = item["lts"], !(lts is NSNull), let v = item["version"] as? String, v.hasPrefix("v") {
                    result = String(v.dropFirst())
                    break
                }
            }
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 20)
        return result
    }

    // MARK: - 官方 pkg 下载

    private static var activeDownloader: PkgDownloader?

    /// 下载官方安装包（node-vX.Y.Z.pkg）
    static func downloadNodePkg(version: String,
                                progress: @escaping (Double) -> Void,
                                completion: @escaping (Bool, String, URL?) -> Void) {
        guard let url = URL(string: "https://nodejs.org/dist/v\(version)/node-v\(version).pkg") else {
            completion(false, "无效的下载地址", nil)
            return
        }
        let d = PkgDownloader()
        activeDownloader = d
        d.onProgress = { pct in progress(pct) }
        d.onComplete = { ok, msg, loc in
            activeDownloader = nil
            completion(ok, msg, loc)
        }
        let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        d.session = session
        let task = session.downloadTask(with: url)
        task.resume()
    }
}

final class PkgDownloader: NSObject, URLSessionDownloadDelegate {
    var session: URLSession?
    var onProgress: ((Double) -> Void)?
    var onComplete: ((Bool, String, URL?) -> Void)?
    private var finished = false

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        finished = true
        onComplete?(true, "下载完成", location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error, !finished {
            finished = true
            onComplete?(false, error.localizedDescription, nil)
        }
    }
}
