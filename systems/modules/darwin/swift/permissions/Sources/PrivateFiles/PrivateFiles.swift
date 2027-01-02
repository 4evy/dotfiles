import Darwin
import System

package func writePrivateFile(_ path: String, bytes: some Sequence<UInt8>) throws {
  let permissions: FilePermissions = [.ownerRead, .ownerWrite]
  let file = try FileDescriptor.open(
    FilePath(path), .writeOnly, options: [.create, .truncate, .noFollow], permissions: permissions)
  try file.closeAfter {
    guard fchmod(file.rawValue, permissions.rawValue) == 0 else { throw Errno(rawValue: errno) }
    try file.writeAll(bytes)
  }
}
