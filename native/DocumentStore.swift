import Foundation
import Darwin
import CryptoKit

struct DuplicateOrigin: Codable {
    let path: String?
    let hasBOM: Bool
    var importedFrom: String?
}

struct SaveIdentity: Codable, Equatable {
    let device: dev_t
    let inode: ino_t
    let created: Int
    let nanos: Int
    init(_ info: stat) {
        device = info.st_dev; inode = info.st_ino
        created = info.st_birthtimespec.tv_sec; nanos = info.st_birthtimespec.tv_nsec
    }
}

struct DiskVersion: Equatable {
    let identity: SaveIdentity
    let bytes: Data

    static func read(_ url: URL, followLink: Bool = false) throws -> DiskVersion {
        let fd = Darwin.open(url.path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followLink ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        let bytes = try handle.readToEnd() ?? Data()
        var now = stat()
        guard fstatat(AT_FDCWD,url.path,&now,followLink ? 0 : AT_SYMLINK_NOFOLLOW) == 0, SaveIdentity(info) == SaveIdentity(now),
              now.st_size == bytes.count, info.st_size == now.st_size,
              info.st_mtimespec.tv_sec == now.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == now.st_mtimespec.tv_nsec else { throw POSIXError(.EBUSY) }
        return DiskVersion(identity:SaveIdentity(info),bytes:bytes)
    }
}

/// Capture the selection before confirmation or image preparation. Absence never grants overwrite.
struct SaveTarget {
    let url: URL
    let parent: SaveIdentity
    let previous: DiskVersion?

    init(_ url: URL) throws {
        self.url = url
        var info = stat()
        guard stat(url.deletingLastPathComponent().path,&info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ImageAssets.failure("无法核对保存目录：" + url.path)
        }
        parent = SaveIdentity(info)
        if lstat(url.path,&info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, access(url.path,W_OK) == 0 else {
                throw ImageAssets.failure("目标只读或不是普通文件，请另存为：" + url.path)
            }
            previous = try DiskVersion.read(url)
        } else {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
            previous = nil
        }
    }

    func verify() throws {
        let latest = try SaveTarget(url)
        guard latest.parent == parent, latest.previous == previous else {
            throw ImageAssets.failure("保存期间目标或目录已变化，未覆盖，请核对后另存为：" + url.path)
        }
    }
}

/// Publication happened. Neither the exchanged file nor its attachments may be rolled back.
struct PublishedConflict: LocalizedError {
    let report: String
    var errorDescription: String? { report }
}

struct RecoveryDraft: Codable {
    let path: String?
    let baseline: Data?
    let text: String
    let ownerPID: Int32
    let updated: Date
    var duplicate: DuplicateOrigin?
    var identity: SaveIdentity?
}

/// Disk state is independent of the web editor; the baseline is exact saved bytes.
final class DocumentStore {
    private(set) var damagedDrafts: [URL] = []
    private(set) var historyWarning: String?
    var current: URL?
    private(set) var identity: SaveIdentity?
    var baseline: Data?
    private(set) var duplicate: DuplicateOrigin?
    var imageBase: URL? { current ?? duplicate?.path.map { URL(fileURLWithPath:$0) } }
    var displayName: String {
        if let current { return current.lastPathComponent }
        if let source = duplicate?.importedFrom {
            return URL(fileURLWithPath:source).deletingPathExtension().lastPathComponent + ".md"
        }
        guard duplicate != nil else { return "未命名.md" }
        return (imageBase?.deletingPathExtension().lastPathComponent ?? "未命名") + " 副本.md"
    }
    let recoveryDirectory: URL
    let recoveryFile: URL
    init(recoveryDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("local.rea.markdown/Recovery")) {
        self.recoveryDirectory = recoveryDirectory
        recoveryFile = recoveryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }
    static func decode(_ data: Data) throws -> String {
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data[...]
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw NSError(domain: "DocumentStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件不是有效 UTF-8，未打开或修改文件。"])
        }
        return text
    }
    var savedText: String { (try? baseline.map(Self.decode)) ?? "" }
    func open(_ url: URL) throws -> String {
        let version = try DiskVersion.read(url,followLink:true)
        let text = try Self.decode(version.bytes)
        try clearRecovery()
        current = url; baseline = version.bytes; identity = version.identity; duplicate = nil
        return text
    }
    func adoptRewrittenBytes(_ bytes: Data) throws {
        guard let current, let disk = try? DiskVersion.read(current), disk.bytes == bytes else {
            throw Self.fileError("引用更新后的文稿已变化，请核对磁盘内容。")
        }
        baseline = bytes; identity = disk.identity
    }
    func new() throws { try clearRecovery(); current = nil; baseline = nil; identity = nil; duplicate = nil }
    func startDuplicate(of source: DocumentStore, text: String) throws {
        duplicate = source.duplicate ?? DuplicateOrigin(path:source.current?.path,hasBOM:source.baseline?.starts(with:[0xef,0xbb,0xbf]) == true)
        try checkpoint(text)
    }
    func startImport(from source: URL, text: String) throws {
        duplicate = DuplicateOrigin(path:nil,hasBOM:false,importedFrom:source.path)
        try checkpoint(text)
    }
    func checkpoint(_ text: String) throws {
        try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        let draft = RecoveryDraft(path: current?.path, baseline: baseline, text: text, ownerPID: getpid(), updated: Date(), duplicate:duplicate, identity:identity)
        try JSONEncoder().encode(draft).write(to: recoveryFile, options: .atomic)
    }
    func clearRecovery() throws {
        if FileManager.default.fileExists(atPath: recoveryFile.path) { try FileManager.default.removeItem(at: recoveryFile) }
    }
    func recoverable() throws -> [(URL, RecoveryDraft)] {
        damagedDrafts = []
        guard FileManager.default.fileExists(atPath: recoveryDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && $0 != recoveryFile }
            .compactMap { url in
                guard let draft = try? JSONDecoder().decode(RecoveryDraft.self, from: Data(contentsOf: url)) else {
                    damagedDrafts.append(url); return nil
                }
                guard draft.ownerPID != getpid(), kill(draft.ownerPID, 0) != 0, errno == ESRCH else { return nil }
                return (url, draft)
            }.sorted { $0.1.updated > $1.1.updated }
    }
    func restore(_ draft: RecoveryDraft, from url: URL) throws {
        // Commit a new copy before touching the previous session's draft.
        let copy = RecoveryDraft(path: draft.path, baseline: draft.baseline, text: draft.text, ownerPID: getpid(), updated: Date(), duplicate:draft.duplicate, identity:draft.identity)
        try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(copy).write(to: recoveryFile, options: .atomic)
        current = draft.path.map { URL(fileURLWithPath: $0) }; baseline = draft.baseline; identity = draft.identity; duplicate = draft.duplicate
        try? FileManager.default.removeItem(at: url)
    }
    func externalState() -> String {
        guard let current, let baseline else { return "unchanged" }
        guard FileManager.default.fileExists(atPath:current.path) else { return "missing" }
        guard let disk = try? DiskVersion.read(current) else { return "unreadable" }
        return disk.identity == identity && disk.bytes == baseline ? "unchanged" : "modified"
    }
    func renameDestination(_ name: String) throws -> URL {
        guard let current, baseline != nil else { throw Self.fileError("请先保存文档。") }
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              name.rangeOfCharacter(from:.controlCharacters) == nil,
              name == name.trimmingCharacters(in:.whitespacesAndNewlines),
              ["md","markdown","txt"].contains((name as NSString).pathExtension.lowercased()) else {
            throw Self.fileError("请输入有效文件名，并保留 .md、.markdown 或 .txt 扩展名。")
        }
        guard externalState() == "unchanged" else { throw Self.fileError("原文件已在外部修改或删除，请先处理磁盘变化。") }
        if name == current.lastPathComponent { return current }
        let target = current.deletingLastPathComponent().standardizedFileURL.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath:target.path) else { throw Self.fileError("同名文件已存在，未覆盖；仅更改大小写时请先使用中间名称。") }
        return target
    }
    func rename(_ name: String) throws -> URL {
        historyWarning = nil
        let target = try renameDestination(name)
        guard let current, current != target else { return target }
        var info = stat()
        guard lstat(current.path,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Self.fileError("原文档不是普通文件，未改名。")
        }
        // Alias normalization can change after the original directory entry disappears.
        let historySource = current.standardizedFileURL
        guard renameatx_np(AT_FDCWD,current.path,AT_FDCWD,target.path,UInt32(RENAME_EXCL)) == 0 else {
            throw Self.fileError("重命名失败，目标已存在或目录不可写，未覆盖：" + target.path)
        }
        self.current = target
        do { try copyHistory(from:historySource,to:target) }
        catch { historyWarning = "文件已重命名，但历史关联复制未完成；旧历史已保留：" + error.localizedDescription }
        return target
    }
    private static func fileError(_ message: String) -> NSError {
        NSError(domain:"DocumentStore",code:3,userInfo:[NSLocalizedDescriptionKey:message])
    }
    static func saveBytes(_ text: String, baseline: Data?) throws -> Data {
        var output = text
        if let baseline {
            let previous = try Self.decode(baseline)
            if previous.contains("\r\n"), !previous.replacingOccurrences(of: "\r\n", with: "").contains("\n") {
                output = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
            }
        }
        var bytes = Data()
        if baseline?.starts(with: [0xef, 0xbb, 0xbf]) == true { bytes.append(contentsOf: [0xef, 0xbb, 0xbf]) }
        bytes.append(Data(output.utf8))
        return bytes
    }
    static func sameFile(_ url: URL, _ other: URL) -> Bool {
        if url.standardizedFileURL == other.standardizedFileURL { return true }
        let a = url.resolvingSymlinksInPath().standardizedFileURL
        let b = other.resolvingSymlinksInPath().standardizedFileURL
        if a == b { return true }
        guard let first = try? a.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier,
              let second = try? b.resourceValues(forKeys:[.fileResourceIdentifierKey]).fileResourceIdentifier else {
            return url.lastPathComponent == other.lastPathComponent &&
                url.deletingLastPathComponent().resolvingSymlinksInPath() == other.deletingLastPathComponent().resolvingSymlinksInPath()
        }
        return first.isEqual(second)
    }
    static func write(_ bytes: Data, to url: URL, exclusive: Bool) throws {
        if exclusive {
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".rea-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:temporary) }
            try bytes.write(to:temporary,options:.withoutOverwriting)
            guard renameatx_np(AT_FDCWD,temporary.path,AT_FDCWD,url.path,UInt32(RENAME_EXCL)) == 0 else { throw Self.fileError("目标已存在或无法创建，未覆盖目标。") }
        } else { try bytes.write(to: url, options: .atomic) }
    }

    private var saveChecks: URL { recoveryDirectory.deletingLastPathComponent().appendingPathComponent("SaveChecks") }

    func pendingSaveReports() throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath:saveChecks.path) else { return [] }
        return try fm.contentsOfDirectory(at:saveChecks,includingPropertiesForKeys:nil).map { dir in
            let note = dir.appendingPathComponent("paths.txt")
            return (try? String(contentsOf:note,encoding:.utf8)) ?? "请核对保存记录：" + dir.path
        }
    }

    @discardableResult
    func save(_ text: String, to url: URL, exclusive: Bool = false, confirmed: SaveTarget? = nil,
              attachments: [URL] = [], beforeCommit: () throws -> Void = {}) throws -> String? {
        if duplicate != nil, let imageBase, Self.sameFile(url,imageBase) {
            throw Self.fileError("副本不能写回原文档路径，请选择新文件名。")
        }
        let target = try confirmed ?? SaveTarget(url)
        guard target.url.path == url.path else { throw Self.fileError("保存路径与确认的目标不符。") }
        if let current, Self.sameFile(url,current) {
            guard let old = target.previous, old.identity == identity, old.bytes == baseline else {
                throw Self.fileError("文件已被其他程序修改、替换或删除，请另存为以保留两个版本。")
            }
        } else if confirmed == nil, target.previous != nil {
            throw Self.fileError("目标已存在，未经确认不会覆盖：" + url.path)
        }
        if target.previous != nil && (exclusive || duplicate != nil) {
            throw Self.fileError("目标已存在，请使用新文件名。")
        }
        let bytes = try Self.saveBytes(text, baseline:duplicate?.hasBOM == true ? Data([0xef,0xbb,0xbf]) : baseline)
        try target.verify()
        if let old = target.previous, old.bytes != bytes { try recordVersion(old.bytes,for:url) }
        let retained = attachments.isEmpty ? "" : "\n以下附件未回滚，请与目标正文一起核对：\n" + attachments.map(\.path).joined(separator:"\n")
        let (written,warning) = try publish(bytes,to:target,retained:retained,beforeCommit:beforeCommit)
        current = url; baseline = bytes; identity = written; duplicate = nil
        var warnings = [warning].compactMap { $0 }
        do { try clearRecovery() }
        catch { warnings.append("旧恢复草稿未清理，请核对后丢弃：" + recoveryFile.path) }
        guard !warnings.isEmpty else { return nil }
        return "文档已保存，但请核对：" + url.path + "\n" + warnings.joined(separator:"\n") + (warning == nil ? retained : "")
    }

    private func publish(_ bytes: Data, to target: SaveTarget, retained: String, beforeCommit: () throws -> Void) throws -> (SaveIdentity,String?) {
        let url = target.url, id = UUID().uuidString
        let folder = url.deletingLastPathComponent().appendingPathComponent(".rea-save-" + id)
        let slot = folder.appendingPathComponent("exchange")
        let record = saveChecks.appendingPathComponent(id)
        let note = record.appendingPathComponent("paths.txt")
        let edit = record.appendingPathComponent("edited.md")
        let report = "目标：" + url.path + "\n编辑稿：" + edit.path + "\n交换文件（可能是外部版本或提交前的编辑稿）：" + slot.path +
            "\n请先复制上述仍存在的文件到安全位置，逐份核对并另存合并结果。确认后可移走此记录目录：" + record.path + retained
        let parent = Darwin.open(url.deletingLastPathComponent().path,O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        defer { close(parent) }
        var info = stat()
        guard fstat(parent,&info) == 0, SaveIdentity(info) == target.parent,
              mkdirat(parent,folder.lastPathComponent,0o700) == 0 else { throw Self.fileError("保存目录变化或不可写：" + folder.path) }
        let staging = openat(parent,folder.lastPathComponent,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { throw Self.fileError("无法打开暂存目录：" + folder.path) }
        defer { close(staging) }
        let fd = openat(staging,"exchange",O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw Self.fileError("无法建立暂存文件：" + slot.path) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var published = false, recorded = false
        func cleanup() -> Bool {
            if unlinkat(parent,folder.lastPathComponent,AT_REMOVEDIR) != 0 { return false }
            guard recorded else { return true }
            if unlink(edit.path) != 0 && errno != ENOENT { return false }
            if unlink(note.path) != 0 && errno != ENOENT { return false }
            return rmdir(record.path) == 0 || errno == ENOENT
        }
        defer {
            if !published {
                var owned = stat(), actual = stat()
                if fstat(fd,&owned) == 0, fstatat(staging,"exchange",&actual,AT_SYMLINK_NOFOLLOW) == 0,
                   SaveIdentity(owned) == SaveIdentity(actual) {
                    unlinkat(staging,"exchange",0)
                }
                _ = cleanup()
            }
        }
        try handle.write(contentsOf:bytes)
        if let old = target.previous {
            let source = openat(parent,url.lastPathComponent,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { throw Self.fileError("目标已变化或无法读取，请另存为。") }
            defer { close(source) }
            guard fstat(source,&info) == 0, SaveIdentity(info) == old.identity,
                  fcopyfile(source,fd,nil,copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw Self.fileError("目标已变化或无法保留原文件属性，请另存为。")
            }
        }
        guard fstat(fd,&info) == 0 else { throw POSIXError(.EIO) }
        let written = DiskVersion(identity:SaveIdentity(info),bytes:bytes)
        try FileManager.default.createDirectory(at:saveChecks,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard mkdir(record.path,0o700) == 0 else { throw Self.fileError("无法建立保存记录：" + record.path) }
        recorded = true
        try Data(report.utf8).write(to:note,options:.withoutOverwriting)
        try bytes.write(to:edit,options:.withoutOverwriting)
        guard try DiskVersion.read(slot) == written else { throw Self.fileError("暂存内容已变化，未保存。") }
        try beforeCommit()
        try target.verify()
        // A checked rename alone could discard a late writer. SWAP keeps the actual displaced inode.
        let flags = target.previous == nil ? RENAME_EXCL : RENAME_SWAP
        guard renameatx_np(staging,"exchange",parent,url.lastPathComponent,UInt32(flags)) == 0 else {
            throw Self.fileError("目标已变化或磁盘不支持安全提交，未覆盖，请另存为：" + url.path)
        }
        published = true
        guard target.previous == nil || (try? DiskVersion.read(slot)) == target.previous,
              (try? DiskVersion.read(url)) == written else {
            throw PublishedConflict(report:"提交时文件发生变化，未自动回滚。请保留编辑稿并核对以下路径。\n" + report)
        }
        if target.previous != nil && unlinkat(staging,"exchange",0) != 0 {
            return (written.identity,"交换文件未清理。\n" + report)
        }
        return (written.identity,cleanup() ? nil : "暂存清理未完成。\n" + report)
    }
}

struct DocumentVersion: Codable {
    let id: String
    let path: String
    let date: Date
    let bytes: Data
}

extension DocumentStore {
    var historyDirectory: URL { recoveryDirectory.deletingLastPathComponent().appendingPathComponent("History") }
    private func versionDirectory(_ url: URL) -> URL {
        let hash = SHA256.hash(data:Data(url.standardizedFileURL.path.utf8)).map { String(format:"%02x",$0) }.joined()
        return historyDirectory.appendingPathComponent(hash)
    }
    func versions(for url: URL) throws -> [DocumentVersion] {
        let directory = versionDirectory(url)
        guard FileManager.default.fileExists(atPath:directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey])
            .filter { $0.pathExtension == "json" }.sorted {
                ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }.prefix(100)
        return try files.map { try JSONDecoder().decode(DocumentVersion.self,from:Data(contentsOf:$0)) }
            .sorted { $0.date > $1.date }
    }
    func recordVersion(_ bytes: Data, for url: URL) throws {
        let directory = versionDirectory(url)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let version = DocumentVersion(id:UUID().uuidString,path:url.path,date:Date(),bytes:bytes)
        try JSONEncoder().encode(version).write(to:directory.appendingPathComponent(version.id + ".json"),options:.atomic)
    }
    func copyHistory(from old: URL, to target: URL) throws {
        let versions = try versions(for:old)
        guard !versions.isEmpty else { return }
        let directory = versionDirectory(target)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for version in versions {
            let copy = DocumentVersion(id:version.id,path:target.path,date:version.date,bytes:version.bytes)
            let file = directory.appendingPathComponent(copy.id + ".json")
            if !FileManager.default.fileExists(atPath:file.path) { try JSONEncoder().encode(copy).write(to:file,options:.withoutOverwriting) }
        }
    }
    func versionText(_ id: String) throws -> String {
        guard let current, let version = try versions(for:current).first(where:{ $0.id == id }) else { throw Self.fileError("历史版本不存在。") }
        return try Self.decode(version.bytes)
    }
    struct MoveResult {
        let status: String
        let removedSource: Bool
    }
    func move(to target: URL, sources: [String]) throws -> String {
        try move(to:target,sources:sources,rewrittenText:savedText).status
    }
    func move(to target: URL, sources: [String], rewrittenText: String) throws -> MoveResult {
        guard let original = current, let originalBytes = baseline, externalState() == "unchanged" else { throw Self.fileError("请先保存并处理外部修改，再移动文档。") }
        guard original.standardizedFileURL != target.standardizedFileURL else { return MoveResult(status:"位置未改变",removedSource:false) }
        let info = try original.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileResourceIdentifierKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true, let identity = info.fileResourceIdentifier else { throw Self.fileError("请选择普通文档进行移动。") }
        let newlines: (UInt8) -> Bool = { $0 == 10 || $0 == 13 }
        guard savedText.utf8.lazy.filter(newlines).elementsEqual(rewrittenText.utf8.lazy.filter(newlines)) else {
            throw Self.fileError("引用规划会改变原文换行，未移动。")
        }
        try recordVersion(originalBytes,for:original)
        let transfer = try ImageTransfer(from:original,to:target,sources:sources)
        let status = try transfer.save(rewrittenText,store:self,exclusive:true)
        // Target commit succeeded. From here on the editor belongs to its new path.
        // On a partial move, both versions and their paths remain available for reconciliation.
        func partial(_ reason: String) -> MoveResult {
            MoveResult(status:status + "；" + reason + "。目标：" + target.path + "，原路径：" + original.path + "。请核对两处文件及文档历史后再处理。",removedSource:false)
        }
        do { try copyHistory(from:original,to:target) }
        catch { return partial("历史关联复制失败，原文件和旧历史保留：" + error.localizedDescription) }
        guard externalState() == "unchanged" else { return partial("目标文件在移动期间变化，原文件保留") }
        let latest = try? URL(fileURLWithPath:original.path).resourceValues(forKeys:[.isSymbolicLinkKey,.fileResourceIdentifierKey])
        guard latest?.isSymbolicLink != true, let latestID = latest?.fileResourceIdentifier, identity.isEqual(latestID),
              (try? Data(contentsOf:original)) == originalBytes else { return partial("原文件在移动期间变化，已停止删除") }
        do { try FileManager.default.removeItem(at:original) }
        catch { return partial("原文件未能删除：" + error.localizedDescription) }
        return MoveResult(status:"文档已移动；" + status + "；原附件保留以免影响其他文档。",removedSource:true)
    }
}
