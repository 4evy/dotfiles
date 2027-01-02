import Algorithms
import Foundation
import OrderedCollections
import Security
import SystemPackage

import enum JSONPath.JSONValue

struct Client {
  // TCC's on-disk identity encoding
  enum Kind: Int {
    case bundleIdentifier = 0
    case absolutePath = 1
  }

  struct SigningRequirement {
    let data: Data
    let expression: String
  }

  let identifier: String
  let type: Kind
  let bundleIdentifier: String?
  var requirement: SigningRequirement?
  var grantPermissions: Bool
}

struct Clients {
  let applications: [Client]
  let systemExecutables: [String: Client]
  let fullDiskAccess: [Client]
  let keyboard: Client?
}

private struct CaskInventory: Decodable {
  struct Cask: Decodable {
    let token: String
    let fullToken: String
    let artifacts: [Artifact]

    enum CodingKeys: String, CodingKey {
      case token, artifacts
      case fullToken = "full_token"
    }
  }

  struct Artifact: Decodable {
    let app: [JSONValue]?

    func application(in directory: FilePath) -> String? {
      guard let app, let source = app.first?.stringValue,
        let target = app.dropFirst().first?["target"]?.stringValue
          ?? FilePath(source).lastComponent?.string,
        target.hasSuffix(".app")
      else { return nil }
      return target.hasPrefix("/") ? target : directory.appending(target).string
    }
  }

  let casks: [Cask]
}

private struct ResourceReceipt: Decodable {
  struct Artifact: Decodable {
    let resources: String
  }

  let artifact: Artifact
}

private func readProgramArguments(_ plist: String) throws -> [String] {
  struct LaunchAgent: Decodable {
    enum CodingKeys: String, CodingKey {
      case programArguments = "ProgramArguments"
    }
    let programArguments: [String]
  }
  let data = try Data(contentsOf: URL(filePath: plist))
  return try PropertyListDecoder().decode(LaunchAgent.self, from: data).programArguments
}

private func checkSecurity(_ status: OSStatus) throws {
  guard status == errSecSuccess else {
    throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
  }
}

private func requirementData(_ requirement: SecRequirement) throws -> Data {
  var data: CFData?
  try checkSecurity(SecRequirementCopyData(requirement, [], &data))
  guard let data else { throw PermissionsError("Missing compiled signing requirement") }
  return data as Data
}

private func compileRequirement(_ expression: String) throws -> Data {
  var requirement: SecRequirement?
  try checkSecurity(SecRequirementCreateWithString(expression as CFString, [], &requirement))
  guard let requirement else { throw PermissionsError("Invalid signing requirement") }
  return try requirementData(requirement)
}

private func identity(
  _ path: String,
  bundle: Bool,
  grantPermissions: Bool = true
) throws -> Client {
  let url = URL(filePath: path)
  let application = bundle ? Bundle(url: url) : nil
  let bundleIdentifier = application?.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
  var code: SecStaticCode?
  try checkSecurity(SecStaticCodeCreateWithPath(url as CFURL, [], &code))
  guard let code else { throw PermissionsError("No code identity: \(path)") }

  var requirement: SecRequirement?
  let status = SecCodeCopyDesignatedRequirement(code, [], &requirement)
  if status == errSecCSUnsigned {
    // Unsigned apps can only be trusted by executable path, not bundle ID
    guard let executable = bundle ? application?.executableURL?.path : path else {
      throw PermissionsError("No executable identity: \(path)")
    }
    writeStderr("Trusting unsigned executable by path: \(executable)")
    return Client(
      identifier: executable, type: .absolutePath, bundleIdentifier: bundleIdentifier,
      requirement: nil, grantPermissions: grantPermissions)
  }
  try checkSecurity(status)
  guard let requirement else { throw PermissionsError("No designated requirement: \(path)") }

  // Check executable code, not mutable resources in patched app bundles
  try checkSecurity(
    SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil))
  var expression: CFString?
  try checkSecurity(SecRequirementCopyString(requirement, [], &expression))
  guard let expression,
    let identifier = bundleIdentifier ?? (bundle ? application?.executableURL?.path : path)
  else {
    throw PermissionsError("No executable identity: \(path)")
  }
  return Client(
    identifier: identifier,
    type: bundleIdentifier == nil ? .absolutePath : .bundleIdentifier,
    bundleIdentifier: bundleIdentifier,
    requirement: .init(data: try requirementData(requirement), expression: expression as String),
    grantPermissions: grantPermissions
  )
}

private func keyboardClient() throws -> Client? {
  let path = "/Library/Application Support/dev.4evy.input/dotfiles-keyboard"
  guard FileManager.default.fileExists(atPath: path) else { return nil }
  let attributes = try Stat(FilePath(path), followTargetSymlink: false)
  guard try realPath(path) == path, attributes.userID == UserID(0), attributes.linkCount == 1
  else { throw PermissionsError("Expected a root-owned, single-link keyboard agent") }
  let client = try identity(path, bundle: false)
  guard client.requirement != nil else { throw PermissionsError("Keyboard agent must be signed") }
  return client
}

private func homebrewCasks(
  expand: (String) -> String,
  account: LocalAccount,
  policy: PermissionsPolicy
) async throws -> (installed: CaskInventory, declared: Set<String>) {
  let brew = account.sudo + [
    "/usr/bin/env",
    "HOMEBREW_NO_AUTO_UPDATE=1",
    policy.applications.homebrew.executable,
  ]
  var declared = Set<String>()
  for file in policy.applications.homebrew.brewfiles {
    let manifest = expand(file)
    if !FileManager.default.fileExists(atPath: manifest) {
      throw PermissionsError("Missing app manifest: \(manifest)")
    }
    let casks = try await runCommand(brew + ["bundle", "list", "--cask", "--file", manifest]).stdout
    declared.formUnion(casks.split(whereSeparator: \.isWhitespace).lazy.map { String($0) })
  }
  let rawInventory = try await runCommand(brew + ["info", "--json=v2", "--cask", "--installed"])
    .output
  let installed = try JSONDecoder().decode(CaskInventory.self, from: rawInventory)
  return (installed, declared)
}

private func addHomebrewApplications(
  _ apps: inout [String: Bool],
  expand: (String) -> String,
  account: LocalAccount,
  policy: PermissionsPolicy
) async throws {
  let (installed, declared) = try await homebrewCasks(expand: expand, account: account, policy: policy)
  let directory = FilePath(policy.applications.homebrew.appDirectory)
  let artifacts = installed.casks.lazy
    .filter { declared.contains($0.token) || declared.contains($0.fullToken) }
    .flatMap(\.artifacts)
  for target in artifacts.compactMap({ $0.application(in: directory) }) {
    apps[target] = true
  }
}

private func farstepResources(
  _ apps: inout [String: Bool],
  expand: (String) -> String,
  policy: PermissionsPolicy
) throws -> OrderedSet<String> {
  var packages = OrderedSet(policy.farstep.packages.map(expand))
  var capturePackages = OrderedSet<String>()
  // Activation runs before launchd installs the new plist
  if let envPkg = ProcessInfo.processInfo.environment["DOTFILES_FARSTEP_PACKAGE"], !envPkg.isEmpty {
    capturePackages.append(envPkg)
  }

  let suffix = "/\(policy.farstep.app)/Contents/MacOS/Farstep"
  for path in policy.farstep.launchAgents {
    let plist = expand(path)
    if !FileManager.default.fileExists(atPath: plist) { continue }
    let args = try readProgramArguments(plist)
    guard let executable = args.first(where: { $0.hasPrefix("/") && $0.hasSuffix(suffix) }) else {
      continue
    }
    let root = String(executable.dropLast(suffix.count))
    // Wrapped launch arguments discover the capture app, not additional Sky clients
    if executable == args.first {
      packages.append(root)
    } else {
      capturePackages.append(root)
    }
  }

  var resources = OrderedSet(policy.sky.resources.map(expand))
  for root in packages {
    let sky = FilePath(root).appending(policy.farstep.sky)
    let receipt = sky.appending(policy.farstep.receipt).string
    guard FileManager.default.fileExists(atPath: receipt) else { continue }
    let data = try Data(contentsOf: URL(filePath: receipt))
    let metadata = try JSONDecoder().decode(ResourceReceipt.self, from: data)
    resources.append(sky.appending(metadata.artifact.resources).string)
  }

  for root in chain(capturePackages, packages) {
    apps[FilePath(root).appending(policy.farstep.app).string] = true
  }
  return resources
}

private func mergeIdentities(_ previous: Client, _ client: Client) throws -> Client {
  var existing = previous
  existing.grantPermissions = existing.grantPermissions || client.grantPermissions
  if let first = previous.requirement, let second = client.requirement, first.data != second.data {
    let merged = "(\(first.expression)) or (\(second.expression))"
    existing.requirement = .init(data: try compileRequirement(merged), expression: merged)
  }
  return existing
}

private func bundleClients(_ apps: [String: Bool]) throws -> [Client] {
  var identifiers: OrderedDictionary<String, Client> = [:]
  let sorted = apps.sorted { left, right in
    left.key.localizedCompare(right.key) == .orderedAscending
  }
  for (path, grantPermissions) in sorted {
    if !FileManager.default.fileExists(atPath: path) { continue }
    let client: Client
    do {
      client = try identity(path, bundle: true, grantPermissions: grantPermissions)
    } catch {
      writeStderr(
        "Skipping app with unusable signing identity: \(path): \(error.localizedDescription)")
      continue
    }
    try identifiers.merge(
      CollectionOfOne((client.identifier, client)), uniquingKeysWith: mergeIdentities)
  }
  return Array(identifiers.values)
}

private func diskAccessClients(
  expand: (String) -> String,
  policy: PermissionsPolicy
) throws -> [Client] {
  var paths = OrderedSet<String>()
  // SSH and Farstep can be attributed to the entry point or its resolved binary
  for template in policy.fullDiskAccessExecutables {
    let path = expand(template)
    if !FileManager.default.fileExists(atPath: path) { continue }
    paths.append(path)
    paths.append(try realPath(path))
  }
  return try paths.map { try identity($0, bundle: false) }
}

private func systemExecutableClients(policy: PermissionsPolicy) throws -> [String: Client] {
  var clients: [String: Client] = [:]
  for name in policy.services.systemExecutables.values.joined() where clients[name] == nil {
    // The policy names signed siblings of this package, not arbitrary binaries
    guard name.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil else {
      throw PermissionsError("Invalid system executable name: \(name)")
    }
    let path = executableDirectory.appending(path: name).path
    guard try realPath(path) == path else {
      throw PermissionsError("Expected the packaged \(name) executable")
    }
    let client = try identity(path, bundle: false)
    guard client.requirement != nil else {
      throw PermissionsError("\(name) must be signed")
    }
    clients[name] = client
  }
  return clients
}

func discoverClients(account: LocalAccount, policy: PermissionsPolicy) async throws -> Clients {
  let repo = defaultRepoDirectory()
  let expand: (String) -> String = { path in
    path
      .replacingOccurrences(of: "{home}", with: account.home)
      .replacingOccurrences(of: "{uid}", with: account.uid)
      .replacingOccurrences(of: "{repo}", with: repo)
  }
  var apps: [String: Bool] = [:]
  for path in policy.applications.targets {
    apps[expand(path)] = false
  }
  for path in policy.applications.bundles {
    apps[expand(path)] = true
  }
  try await addHomebrewApplications(&apps, expand: expand, account: account, policy: policy)
  let resources = try farstepResources(&apps, expand: expand, policy: policy)
  for (root, name) in product(resources.lazy.map { FilePath($0) }, policy.sky.apps) {
    apps[root.appending(name).string] = true
  }
  return Clients(
    applications: try bundleClients(apps),
    systemExecutables: try systemExecutableClients(policy: policy),
    fullDiskAccess: try diskAccessClients(expand: expand, policy: policy),
    keyboard: try keyboardClient()
  )
}
