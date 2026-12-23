import Foundation
import OrderedCollections
import Security

import enum JSONPath.JSONValue

struct Client {
  var identifier: String
  var type: Int
  var requirement: Data?
  var expression: String?
  var bundleIdentifier: String?
  var grantPermissions: Bool
}

struct Clients {
  let applications: [Client]
  let fullDiskAccess: [Client]
  let arctis: Client?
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
  }

  let casks: [Cask]
}

private struct ResourceReceipt: Decodable {
  struct Artifact: Decodable {
    let resources: String
  }

  let artifact: Artifact
}

private enum InputAgent: String {
  case arctis = "arctis-volume-keys"
  case keyboard = "dotfiles-keyboard"

  func matches(_ path: String) -> Bool {
    switch self {
    case .arctis:
      // The installed LaunchAgent may still refer to the standalone package
      path.wholeMatch(
        of:
          #/\/nix\/store\/[0-9a-z]{32}-(?:arctis-volume-keys|dotfiles-darwin)\/bin\/arctis-volume-keys/#
      ) != nil
    case .keyboard:
      path.wholeMatch(of: #/\/nix\/store\/[0-9a-z]{32}-dotfiles-darwin\/bin\/dotfiles-keyboard/#)
        != nil
    }
  }
}

private func joinPath(_ base: String, _ component: String) -> String {
  (base as NSString).appendingPathComponent(component)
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
      identifier: executable, type: TCCClientTypes.absolutePath, requirement: nil,
      expression: nil, bundleIdentifier: bundleIdentifier, grantPermissions: grantPermissions)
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
    type: bundleIdentifier == nil ? TCCClientTypes.absolutePath : TCCClientTypes.bundleIdentifier,
    requirement: try requirementData(requirement),
    expression: expression as String,
    bundleIdentifier: bundleIdentifier,
    grantPermissions: grantPermissions
  )
}

private func inputClient(_ agent: InputAgent, home: String, environment: String) throws -> Client? {
  let path: String
  if let configured = ProcessInfo.processInfo.environment[environment] {
    path = configured
  } else {
    let plist = joinPath(home, "Library/LaunchAgents/dev.4evy.\(agent.rawValue).plist")
    if !FileManager.default.fileExists(atPath: plist) { return nil }
    guard let executable = try readProgramArguments(plist).first(where: agent.matches) else {
      throw PermissionsError("No \(agent.rawValue) path in \(plist)")
    }
    path = executable
  }
  guard agent.matches(path), try realPath(path) == path else {
    throw PermissionsError("Expected the \(agent.rawValue) Nix store path")
  }
  let client = try identity(path, bundle: false)
  guard client.requirement != nil else {
    throw PermissionsError("\(agent.rawValue) must be signed")
  }
  return client
}

private func homebrewCasks(
  expand: (String) -> String,
  user: String,
  policy: PermissionsPolicy
) async throws -> (installed: CaskInventory, declared: Set<String>) {
  let brew = [
    "/usr/bin/sudo",
    "-H",
    "-u",
    user,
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
    for token in casks.split(whereSeparator: { $0.isWhitespace }) {
      declared.insert(String(token))
    }
  }
  let rawInventory = try await runCommand(brew + ["info", "--json=v2", "--cask", "--installed"])
    .output
  let installed = try JSONDecoder().decode(CaskInventory.self, from: rawInventory)
  return (installed, declared)
}

private func applicationArtifact(
  _ app: [JSONValue],
  appDirectory: String
) -> String? {
  guard let source = app.first?.stringValue else { return nil }
  let target =
    app.dropFirst().first?["target"]?.stringValue ?? (source as NSString).lastPathComponent
  if !target.hasSuffix(".app") { return nil }
  return target.hasPrefix("/") ? target : joinPath(appDirectory, target)
}

private func addHomebrewApplications(
  _ apps: inout [String: Bool],
  expand: (String) -> String,
  user: String,
  policy: PermissionsPolicy
) async throws {
  let (installed, declared) = try await homebrewCasks(expand: expand, user: user, policy: policy)
  for cask in installed.casks {
    if !declared.contains(cask.token) && !declared.contains(cask.fullToken) {
      continue
    }
    for artifact in cask.artifacts {
      if let target = applicationArtifact(
        artifact.app ?? [],
        appDirectory: policy.applications.homebrew.appDirectory
      ) {
        apps[target] = true
      }
    }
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
    capturePackages.append(root)
    let sky = joinPath(root, policy.farstep.sky)
    let receipt = joinPath(sky, policy.farstep.receipt)
    if !FileManager.default.fileExists(atPath: receipt) { continue }
    let data = try Data(contentsOf: URL(fileURLWithPath: receipt))
    let metadata = try JSONDecoder().decode(ResourceReceipt.self, from: data)
    resources.append(joinPath(sky, metadata.artifact.resources))
  }

  for root in capturePackages {
    apps[joinPath(root, policy.farstep.app)] = true
  }
  return resources
}

private func mergeIdentity(_ existing: inout Client, _ client: Client) throws {
  existing.grantPermissions = existing.grantPermissions || client.grantPermissions
  if let clientExpression = client.expression,
    let existingExpression = existing.expression,
    let clientRequirement = client.requirement,
    existing.requirement != clientRequirement
  {
    let merged = "(\(existingExpression)) or (\(clientExpression))"
    existing.expression = merged
    existing.requirement = try compileRequirement(merged)
  }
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
    if var existing = identifiers[client.identifier] {
      try mergeIdentity(&existing, client)
      identifiers[client.identifier] = existing
    } else {
      identifiers[client.identifier] = client
    }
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

func discoverClients(
  home: String,
  uid: String,
  user: String,
  policy: PermissionsPolicy
) async throws -> Clients {
  let repo = defaultRepoDirectory()
  let expand: (String) -> String = { path in
    path
      .replacingOccurrences(of: "{home}", with: home)
      .replacingOccurrences(of: "{uid}", with: uid)
      .replacingOccurrences(of: "{repo}", with: repo)
  }
  var apps: [String: Bool] = [:]
  for path in policy.applications.targets {
    apps[expand(path)] = false
  }
  for path in policy.applications.bundles {
    apps[expand(path)] = true
  }
  try await addHomebrewApplications(&apps, expand: expand, user: user, policy: policy)
  let resources = try farstepResources(&apps, expand: expand, policy: policy)
  for root in resources {
    for name in policy.sky.apps {
      apps[joinPath(root, name)] = true
    }
  }
  return Clients(
    applications: try bundleClients(apps),
    fullDiskAccess: try diskAccessClients(expand: expand, policy: policy),
    arctis: try inputClient(.arctis, home: home, environment: "DOTFILES_ARCTIS_VOLUME_KEYS"),
    keyboard: try inputClient(.keyboard, home: home, environment: "DOTFILES_KEYBOARD")
  )
}
