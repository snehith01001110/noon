import CryptoKit
import Darwin
import Foundation
import IndexStoreDB

// Explicit command-line export only. This tool queries an existing compiler index; it does not build the repository.
struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ value: String) { description = value }
}
func require(_ condition: Bool, _ message: String) throws {
  if !condition { throw Failure(message) }
}
func validText(_ text: String, limit: Int, allowEmpty: Bool = false) -> Bool {
  (allowEmpty || !text.isEmpty) && text.utf8.count <= limit
    && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
}
func git(_ root: String, _ args: [String]) throws -> Data {
  let process = Process()
  let output = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
  process.arguments = ["-C", root] + args
  process.standardOutput = output
  process.standardError = FileHandle.standardError
  try process.run()
  var data = Data()
  while let chunk = try output.fileHandleForReading.read(upToCount: 16384), !chunk.isEmpty {
    data.append(chunk)
    if data.count > 4 * 1024 * 1024 {
      process.terminate()
      process.waitUntilExit()
      throw Failure("Git inventory exceeds 4 MiB")
    }
  }
  process.waitUntilExit()
  try require(
    process.terminationStatus == 0 && data.count <= 4 * 1024 * 1024,
    "Git inventory failed or exceeded its limit")
  return data
}
func field(_ hash: inout SHA256, _ bytes: Data) {
  var size = UInt64(bytes.count).bigEndian
  withUnsafeBytes(of: &size) { hash.update(data: Data($0)) }
  hash.update(data: bytes)
}
func hex(_ hash: SHA256.Digest) -> String { hash.map { String(format: "%02x", $0) }.joined() }
func encoded(_ path: String) -> String {
  Data(path.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
struct Stamp: Equatable {
  let device: dev_t
  let inode: ino_t
  let mode: mode_t
  let size: off_t
  let modified: timespec
  let changed: timespec
  init(_ s: stat) {
    device = s.st_dev
    inode = s.st_ino
    mode = s.st_mode
    size = s.st_size
    modified = s.st_mtimespec
    changed = s.st_ctimespec
  }
  static func == (a: Self, b: Self) -> Bool {
    a.device == b.device && a.inode == b.inode && a.mode == b.mode && a.size == b.size
      && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
      && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
  }
  var newest: Date {
    Date(
      timeIntervalSince1970: max(
        Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9,
        Double(changed.tv_sec) + Double(changed.tv_nsec) / 1e9))
  }
}
func safeFile(_ root: String, _ raw: String) throws -> (Data, Stamp) {
  let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
  try require(
    !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." },
    "Invalid repository path")
  var fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
  try require(fd >= 0, "Cannot open repository root")
  defer { close(fd) }
  for part in parts.dropLast() {
    let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    try require(next >= 0, "Symlink or inaccessible parent; export unavailable")
    close(fd)
    fd = next
  }
  let file = openat(fd, String(parts.last!), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
  try require(file >= 0, "Symlink or inaccessible source; export unavailable")
  defer { close(file) }
  var before = stat()
  try require(
    fstat(file, &before) == 0 && before.st_mode & S_IFMT == S_IFREG
      && before.st_size <= 16 * 1024 * 1024,
    "Only bounded regular files can establish compiler freshness")
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 16384)
  while true {
    let n = read(file, &buffer, buffer.count)
    try require(n >= 0, "Source read failed")
    if n == 0 { break }
    data.append(contentsOf: buffer.prefix(n))
    try require(data.count <= 16 * 1024 * 1024, "Source exceeded export limit")
  }
  var after = stat()
  try require(
    fstat(file, &after) == 0 && Stamp(before) == Stamp(after), "Source changed during export")
  return (data, Stamp(after))
}
struct Inventory {
  let hash: String
  let head: String
  let stamps: [String: Stamp]
  let newest: Date
}
func inventory(_ root: String) throws -> Inventory {
  let headData = try git(root, ["rev-parse", "HEAD"])
  let head = String(decoding: headData, as: UTF8.self).trimmingCharacters(
    in: .whitespacesAndNewlines)
  let list = try git(root, ["ls-files", "--cached", "--others", "--exclude-standard", "-z"])
  var paths = Set<String>()
  for value in list.split(separator: 0) {
    guard let path = String(data: Data(value), encoding: .utf8) else {
      throw Failure("Non-UTF8 names need syntax indexing; semantic export unavailable")
    }
    paths.insert(path)
  }
  try require(paths.count <= 50_000, "Inventory exceeded export limit")
  var stamps = [String: Stamp]()
  var hash = SHA256()
  var total = 0
  var newest = Date.distantPast
  for raw in paths.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
    let (data, stamp) = try safeFile(root, raw)
    total += data.count
    try require(total <= 64 * 1024 * 1024, "Inventory exceeds 64 MiB")
    var source = SHA256()
    var mode = UInt32(stamp.mode & 0o111).bigEndian
    withUnsafeBytes(of: &mode) { source.update(data: Data($0)) }
    source.update(data: data)
    field(&hash, Data(raw.utf8))
    field(&hash, Data("regular".utf8))
    field(&hash, Data(source.finalize()))
    stamps[raw] = stamp
    newest = max(newest, stamp.newest)
  }
  return Inventory(hash: hex(hash.finalize()), head: head, stamps: stamps, newest: newest)
}
struct Location: Codable {
  let line: Int
  let column: Int
}
struct Reference: Codable {
  let source_path: String
  let target_path: String
  let source_location: Location
  let target_location: Location
  let symbol_usr: String
  let symbol_name: String
  let target_module: String
}
struct Snapshot: Encodable {
  let schema_version = 1
  let producer = "atlas-indexstoredb-v1"
  let repository_root: String
  let head_commit: String
  let inventory_hash: String
  let omitted_references: Int
  let references: [Reference]
}
func run() throws {
  let args = CommandLine.arguments
  try require(
    args.count == 4,
    "Usage: atlas-swift-evidence REPOSITORY_ROOT EXISTING_INDEX_STORE LIB_INDEXSTORE_DYLIB")
  guard let canonical = realpath(args[1], nil) else {
    throw Failure("Cannot resolve repository root")
  }
  defer { free(canonical) }
  let root = String(cString: canonical)
  let before = try inventory(root)
  let privateDB = FileManager.default.temporaryDirectory.appendingPathComponent(
    "atlas-indexstore-export-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: privateDB) }
  let library = try IndexStoreLibrary(dylibPath: args[3])
  let index = try IndexStoreDB(
    storePath: args[2], databasePath: privateDB.path, library: library,
    waitUntilDoneInitializing: true, enableOutOfDateFileWatching: false)
  index.pollForUnitChangesAndWait()
  let deadline = Date().addingTimeInterval(15)
  var symbols = [String: SymbolOccurrence]()
  var exceeded = false
  var names = [String]()
  var queryCount = 0
  func withinBudget() -> Bool {
    queryCount += 1
    return queryCount <= 100_000 && Date() <= deadline
  }
  index.forEachSymbolName { name in
    if names.count >= 50_000 || !withinBudget() || !validText(name, limit: 4096) {
      exceeded = true
      return false
    }
    names.append(name)
    return true
  }
  for name in names {
    index.forEachCanonicalSymbolOccurrence(byName: name) { occurrence in
      if symbols.count >= 50_000 || !withinBudget()
        || !validText(occurrence.symbol.usr, limit: 2048)
      {
        exceeded = true
        return false
      }
      if occurrence.symbolProvider == .swift && !occurrence.location.isSystem {
        symbols[occurrence.symbol.usr] = occurrence
      }
      return true
    }
    if exceeded { break }
  }
  try require(!exceeded, "Compiler symbol query exceeded export budget")
  func local(_ location: SymbolLocation) -> String? {
    let prefix = root + "/"
    guard location.path.hasPrefix(prefix) else { return nil }
    let raw = String(location.path.dropFirst(prefix.count))
    guard raw.hasSuffix(".swift"), before.stamps[raw] != nil else { return nil }
    return raw
  }
  var references = [Reference]()
  var seen = Set<String>()
  var omitted = 0
  for usr in symbols.keys.sorted() {
    try require(Date() < deadline, "Compiler query exceeded export budget")
    var definitions = [SymbolOccurrence]()
    var definitionCount = 0
    index.forEachSymbolOccurrence(byUSR: usr, roles: [.definition, .declaration]) { occurrence in
      definitionCount += 1
      if definitionCount > 50_000 || !withinBudget() {
        exceeded = true
        return false
      }
      if occurrence.symbolProvider == .swift && local(occurrence.location) != nil {
        definitions.append(occurrence)
      }
      return true
    }
    try require(!exceeded, "Compiler declarations exceeded export budget")
    let distinct = Dictionary(
      grouping: definitions,
      by: {
        "\($0.location.path):\($0.location.line):\($0.location.utf8Column):\($0.location.moduleName)"
      })
    guard distinct.count == 1, let target = definitions.first,
      let targetPath = local(target.location)
    else { continue }
    try require(
      target.location.timestamp >= before.newest,
      "Compiler build is stale relative to repository sources/configuration")
    var count = 0
    index.forEachSymbolOccurrence(byUSR: usr, roles: .reference) { source in
      count += 1
      if count > 50_000 || !withinBudget() {
        exceeded = true
        return false
      }
      guard source.symbolProvider == .swift, let sourcePath = local(source.location) else {
        return true
      }
      guard validText(source.symbol.name, limit: 256),
        validText(target.location.moduleName, limit: 256, allowEmpty: true),
        [source.location, target.location].allSatisfy({
          $0.line > 0 && $0.line <= 1_000_000 && $0.utf8Column > 0 && $0.utf8Column <= 1_048_576
        })
      else {
        exceeded = true
        return false
      }
      if source.location.timestamp < before.newest {
        exceeded = true
        return false
      }
      let key = "\(sourcePath):\(source.location.line):\(source.location.utf8Column):\(usr)"
      guard seen.insert(key).inserted else { return true }
      if references.count == 128 {
        omitted += 1
        return true
      }
      references.append(
        Reference(
          source_path: encoded(sourcePath), target_path: encoded(targetPath),
          source_location: Location(line: source.location.line, column: source.location.utf8Column),
          target_location: Location(line: target.location.line, column: target.location.utf8Column),
          symbol_usr: usr, symbol_name: source.symbol.name,
          target_module: target.location.moduleName))
      return true
    }
    try require(!exceeded, "Compiler occurrences are stale or exceeded export budget")
  }
  try require(
    !references.isEmpty, "No current local Swift compiler references; build/index unavailable")
  let after = try inventory(root)
  try require(
    before.hash == after.hash && before.head == after.head && before.stamps == after.stamps,
    "Repository changed during compiler export")
  let result = Snapshot(
    repository_root: root, head_commit: before.head, inventory_hash: before.hash,
    omitted_references: omitted, references: references)
  let output = try JSONEncoder().encode(result)
  try require(
    output.count <= 56 * 1024,
    "Compiler projection exceeds 56 KiB; use a smaller fixture/repository")
  FileHandle.standardOutput.write(output)
}
do { try run() } catch {
  FileHandle.standardError.write(Data("\(error)\n".utf8))
  exit(1)
}
