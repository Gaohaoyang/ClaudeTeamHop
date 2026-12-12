import Foundation

/// A tiny Node script around classic-level, for reading and writing the Claude in Chrome
/// extension's chrome.storage.local (a LevelDB folder). The package is pinned and installed
/// without running install scripts; it ships prebuilt binaries for macOS.
enum Helper {
    static let script = #"""
    import { ClassicLevel } from 'classic-level';
    const [cmd, dir, payload] = process.argv.slice(2);
    const db = new ClassicLevel(dir, { createIfMissing: false, keyEncoding: 'utf8', valueEncoding: 'utf8' });
    await db.open();
    try {
      if (cmd === 'read') {
        const keys = JSON.parse(payload);
        const out = {};
        for (const k of keys) {
          const v = await db.get(k);
          if (v !== undefined) { try { out[k] = JSON.parse(v); } catch { out[k] = v; } }
        }
        console.log(JSON.stringify(out));
      } else if (cmd === 'write') {
        const { set = {}, del = [] } = JSON.parse(payload);
        const ops = [
          ...Object.entries(set).map(([key, value]) => ({ type: 'put', key, value: JSON.stringify(value) })),
          ...del.map((key) => ({ type: 'del', key })),
        ];
        await db.batch(ops, { sync: true });
        console.log(JSON.stringify({ ok: true, ops: ops.length }));
      } else {
        throw new Error('unknown command ' + cmd);
      }
    } finally {
      await db.close();
    }
    """#

    static let packageJSON = #"{ "name": "claudeteamhop-helper", "private": true, "type": "module", "dependencies": { "classic-level": "2.0.0" } }"#

    static func nodePath(_ cfg: Config) -> String? {
        let fm = FileManager.default
        if let p = cfg.nodePath, fm.isExecutableFile(atPath: p) { return p }
        for p in ["/opt/homebrew/bin/node", "/usr/local/bin/node"] where fm.isExecutableFile(atPath: p) { return p }
        let fnm = Paths.home.appendingPathComponent(".local/share/fnm/node-versions")
        if let versions = try? fm.contentsOfDirectory(atPath: fnm.path) {
            let sorted = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            for v in sorted {
                let p = fnm.appendingPathComponent(v).appendingPathComponent("installation/bin/node").path
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        let r = run("/bin/zsh", ["-lc", "command -v node"], timeout: 20)
        let p = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return fm.isExecutableFile(atPath: p) ? p : nil
    }

    static var installed: Bool {
        FileManager.default.fileExists(atPath: Paths.helperDir.appendingPathComponent("node_modules/classic-level").path)
            && FileManager.default.fileExists(atPath: Paths.helperDir.appendingPathComponent("ldb.mjs").path)
    }

    @discardableResult
    static func install(_ cfg: Config) -> Bool {
        guard let node = nodePath(cfg) else { Log.info("找不到 node，可在 config.json 里设 nodePath"); return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.helperDir, withIntermediateDirectories: true)
        try? script.write(to: Paths.helperDir.appendingPathComponent("ldb.mjs"), atomically: true, encoding: .utf8)
        try? packageJSON.write(to: Paths.helperDir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        if installed { return true }
        let npm = URL(fileURLWithPath: node).deletingLastPathComponent().appendingPathComponent("npm").path
        Log.info("安装 LevelDB 辅助脚本（npm install classic-level）…")
        let r = run("/bin/zsh", ["-c", "cd \"\(Paths.helperDir.path)\" && PATH=\"\(URL(fileURLWithPath: node).deletingLastPathComponent().path):$PATH\" \"\(npm)\" install --no-audit --no-fund --omit=dev --ignore-scripts"], timeout: 300)
        if !r.ok { Log.info("npm install 失败：\(r.err.suffix(400))") }
        return installed
    }

    private static func call(_ cfg: Config, _ args: [String]) -> [String: Any]? {
        guard let node = nodePath(cfg), install(cfg) else { return nil }
        let r = run(node, [Paths.helperDir.appendingPathComponent("ldb.mjs").path] + args, timeout: 60)
        guard r.ok, let data = r.out.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8) else {
            Log.info("LevelDB 辅助脚本出错：\(r.err.suffix(300))")
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Reads keys from a copy of the folder, so it works while Chrome holds the database lock.
    static func read(_ cfg: Config, folder: URL, keys: [String]) -> [String: Any]? {
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appendingPathComponent("claudeteamhop-ldb-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: copy) }
        do { try fm.copyItem(at: folder, to: copy) } catch { Log.info("复制扩展存储失败：\(error)"); return nil }
        try? fm.removeItem(at: copy.appendingPathComponent("LOCK"))
        let keysJSON = String(decoding: try! JSONSerialization.data(withJSONObject: keys), as: UTF8.self)
        return call(cfg, ["read", copy.path, keysJSON])
    }

    /// Writes in place; the owner (Chrome) must not be running.
    static func write(_ cfg: Config, folder: URL, set: [String: Any], delete: [String]) -> Bool {
        let payload: [String: Any] = ["set": set, "del": delete]
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        return (call(cfg, ["write", folder.path, json])?["ok"] as? Bool) == true
    }
}
