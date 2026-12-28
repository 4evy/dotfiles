{
  lib,
  hostPlatform,
  workspace,
}:
{ fetchurl }:
let
  inherit (lib.lists)
    elem
    elemAt
    filter
    head
    map
    ;
  inherit (lib.strings) hasPrefix;
  # Bun emits JSON with trailing commas before closing delimiters. Matching a
  # literal newline keeps commas inside package names and URLs untouched
  lock = lib.strings.fromJSON (
    lib.strings.concatMapStrings (part: if lib.strings.isString part then part else head part) (
      lib.strings.split ",(\n[[:blank:]]*[]}])" (lib.trivial.readFile ../../../bun.lock)
    )
  );
  workspaces = lib.attrsets.mapAttrs' (
    _: value: lib.attrsets.nameValuePair value.name value
  ) lock.workspaces;
  metadata = key: workspaces.${key} or (elemAt lock.packages.${key} 2);

  # Resolve nested overrides by walking package boundaries, not slash components
  # (e.g. foo/@scope/bar)
  resolve =
    owner: name:
    if owner == "." then
      name
    else if lock.packages ? "${owner}/${name}" then
      "${owner}/${name}"
    else
      let
        dir = dirOf owner;
        parent = if hasPrefix "@" (baseNameOf dir) then dirOf dir else dir;
      in
      resolve parent name;

  matches =
    actual: allowed:
    let
      values = lib.lists.toList allowed;
      positive = filter (s: !hasPrefix "!" s) values;
    in
    !(elem "!${actual}" values) && (positive == [ ] || elem actual positive);
  supported =
    key:
    let
      pkg = metadata key;
    in
    matches hostPlatform.node.platform (pkg.os or [ ])
    && matches hostPlatform.node.arch (pkg.cpu or [ ])
    && matches hostPlatform.libc (pkg.libc or [ ]);

  closure = lib.trivial.genericClosure {
    startSet = [ { key = workspace; } ];
    operator =
      { key }:
      let
        pkg = metadata key;
        peers = lib.attrsets.removeAttrs (pkg.peerDependencies or { }) (pkg.optionalPeers or [ ]);
        required = lib.attrsets.attrNames ((pkg.dependencies or { }) // peers);
        optional = map (resolve key) (lib.attrsets.attrNames (pkg.optionalDependencies or { }));
      in
      map (key: { inherit key; }) (map (resolve key) required ++ filter supported optional);
  };
  # Bun links workspaces from src; only registry packages need cache entries
  registry = filter ({ key }: !(workspaces ? ${key})) closure;
in
lib.attrsets.genAttrs' registry (
  { key }:
  let
    entry = lock.packages.${key};
    id = head entry;
    parts = lib.strings.match "(.+)@([^@]+)" id;
    name = head parts;
    version = elemAt parts 1;
    tarball = elemAt entry 1;
  in
  lib.attrsets.nameValuePair id (fetchurl {
    url =
      if tarball != "" then
        tarball
      else
        "https://registry.npmjs.org/${name}/-/${baseNameOf name}-${version}.tgz";
    hash = elemAt entry 3;
  })
)
