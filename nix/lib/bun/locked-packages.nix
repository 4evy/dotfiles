{
  lib,
  hostPlatform,
  workspace,
}:
let
  # Bun emits JSON with trailing commas before closing delimiters. Matching a
  # literal newline keeps commas inside package names and URLs untouched
  lock = builtins.fromJSON (
    lib.concatMapStrings (part: if builtins.isString part then part else builtins.head part) (
      builtins.split ",(\n[[:blank:]]*[]}])" (builtins.readFile ../../../bun.lock)
    )
  );
  workspaces = lib.mapAttrs' (_: value: lib.nameValuePair value.name value) lock.workspaces;
  metadata = key: workspaces.${key} or (builtins.elemAt lock.packages.${key} 2);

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
        dir = builtins.dirOf owner;
        parent = if lib.hasPrefix "@" (builtins.baseNameOf dir) then builtins.dirOf dir else dir;
      in
      resolve parent name;

  matches =
    actual: allowed:
    let
      values = lib.toList allowed;
      positive = builtins.filter (s: !lib.hasPrefix "!" s) values;
    in
    !(builtins.elem "!${actual}" values) && (positive == [ ] || builtins.elem actual positive);
  supported =
    key:
    let
      pkg = metadata key;
    in
    matches hostPlatform.node.platform (pkg.os or [ ])
    && matches hostPlatform.node.arch (pkg.cpu or [ ])
    && matches hostPlatform.libc (pkg.libc or [ ]);

  closure = builtins.genericClosure {
    startSet = [ { key = workspace; } ];
    operator =
      { key }:
      let
        pkg = metadata key;
        peers = removeAttrs (pkg.peerDependencies or { }) (pkg.optionalPeers or [ ]);
        required = builtins.attrNames ((pkg.dependencies or { }) // peers);
        optional = map (resolve key) (builtins.attrNames (pkg.optionalDependencies or { }));
      in
      map (key: { inherit key; }) (map (resolve key) required ++ builtins.filter supported optional);
  };
in
# Bun links workspaces from src; only registry packages need cache entries
map ({ key }: builtins.head lock.packages.${key}) (
  builtins.filter ({ key }: !(workspaces ? ${key})) closure
)
