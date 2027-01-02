{
  pkgs,
  inputs,
  environment ? { },
}:
let
  inherit (pkgs) lib writeText;
  passthru.updateScript = pkgs.dotfilesPackageUpdaters.localWorkspace;
  # Empty environment values use the same defaults as missing ones
  env = lib.attrsets.filterAttrs (_: value: value != "") environment;
  platform =
    env.HJEM_PLATFORM or (
      if pkgs.stdenv.hostPlatform.isDarwin then
        "darwin"
      else if builtins ? currentSystem && lib.trivial.pathExists /etc/NIXOS then
        "nixos"
      else
        "linux"
    );
  os = if platform == "nixos" then "linux" else platform;
  home = env.HOME or (if os == "darwin" then "/Users/evy" else "/var/home/evy");
  repository =
    env.HJEM_WORKING_TREE
      or (if os == "darwin" then "/Users/evy/Developer/dotfiles" else "/var/home/evy/dotfiles");
  brewPrefix =
    env.HOMEBREW_PREFIX or (if os == "darwin" then "/opt/homebrew" else "/home/linuxbrew/.linuxbrew");
  discordData = "${env.XDG_DATA_HOME or "${home}/.local/share"}/discord-phoenix";
  path = lib.lists.remove "" (lib.strings.splitString ":" (env.PATH or ""));
  metadata = import ../../manifest.nix { inherit lib; };
  inherit (import ../../../data/nix/applications.nix) fedora;

  /**
    Check optional application and OS restrictions on a file or hook
    Only Fedora filters applications; only templates treat `systems = []`
    as unrestricted

    # Type
    `enabled :: AttrSet -> Bool`

    # Examples
    `enabled { }` returns `true` because no platform restriction was supplied
  */
  enabled =
    entry:
    (platform != "linux" || !(entry ? application) || fedora.${entry.application})
    && (
      !(entry ? systems)
      || lib.lists.elem os entry.systems
      || (entry.nixGenerated or false && entry.systems == [ ])
    );

  /**
    Find the first path for a name in the supplied host `PATH`

    # Type
    `commandPath :: String -> (String | Null)`

    # Examples
    With `PATH = "/usr/bin"` on macOS, `commandPath "ssh"` returns `"/usr/bin/ssh"`
  */
  commandPath =
    name: lib.lists.findFirst lib.trivial.pathExists null (lib.lists.map (dir: "${dir}/${name}") path);

  /**
    Expand the given literal markers in one pass, leaving other text alone

    # Type
    `replace :: { [String] :: String } -> String -> String`

    # Examples
    `replace { "@HOME@" = "/Users/evy"; } "@HOME@/.config"` returns
    `"/Users/evy/.config"`
  */
  replace =
    markers:
    lib.strings.replaceStrings (lib.attrsets.attrNames markers) (lib.attrsets.attrValues markers);
  paths = {
    "@HOME@" = home;
    "@REPOSITORY@" = repository;
  };

  /**
    Expand host paths in static files and hook arguments

    # Type
    `substitute :: String -> String`

    # Examples
    With `home = "/Users/evy"`, `substitute "@HOME@/.config"` returns
    `"/Users/evy/.config"`
  */
  substitute = replace (
    paths
    // {
      "@OS@" = os;
      "@HOMEBREW_PREFIX@" = brewPrefix;
    }
  );
  files = import ./files.nix {
    inherit
      pkgs
      inputs
      home
      os
      commandPath
      paths
      replace
      substitute
      ;
    configHome = env.XDG_CONFIG_HOME or "";
    sunbirdHome = env.PHOENIX_HOME or "${env.LIBDISCORD_DATA_DIR or discordData}/sunbird";
    includeDiscord = platform == "linux" && fedora.discord;
    # Only static entries probe tools installed on the deployment host
    entries = lib.lists.filter (
      entry:
      enabled entry
      && (
        entry.nixGenerated or false || !(entry ? requireCommand) || commandPath entry.requireCommand != null
      )
    ) metadata.files;
  };
  shellHooks = import ./hooks.nix { inherit pkgs os brewPrefix; };
  # Include every platform so disabled hooks are not mistaken for dead code
  shellHookNames = lib.lists.map (entry: entry.name) (
    lib.lists.filter (entry: !(entry ? command)) metadata.hooks
  );
  missingShellHooks = lib.lists.subtractLists (lib.attrsets.attrNames shellHooks) shellHookNames;
  unusedShellHooks = lib.lists.subtractLists shellHookNames (lib.attrsets.attrNames shellHooks);
  # The runner in home/deploy/apply.ts executes these after Hjem switches
  hooks = lib.lists.map (
    entry:
    let
      inherit (entry) name;
      application = pkgs.writeShellApplication (
        {
          inherit passthru;
          name = "hjem-hook-${name}";
          bashOptions = [
            "errexit"
            "nounset"
          ];
        }
        // shellHooks.${name}
      );
      command =
        if entry ? command then
          lib.lists.map substitute entry.command
        else
          [ (lib.meta.getExe application) ];
      # Fingerprint the same checkout snapshot that produced the managed files
      files = lib.attrsets.genAttrs (entry.inputs or [ ]) (
        path: lib.filesystem.hashFile "sha256" (../../.. + "/${path}")
      );
    in
    {
      inherit name command;
      fingerprint =
        if entry.onChange or false then
          builtins.hashString "sha256" (lib.strings.toJSON { inherit command files; })
        else
          null;
    }
  ) (lib.lists.filter enabled metadata.hooks);
  manifest = import ./manifest.nix {
    inherit pkgs inputs home;
    files = files ++ import ./externals.nix { inherit inputs lib os; };
  };
in
assert lib.asserts.assertMsg (lib.strings.hasPrefix "/" home)
  "Hjem requires an absolute home directory";
assert lib.asserts.assertMsg (lib.strings.hasPrefix "/" repository)
  "Hjem requires an absolute checkout path";
assert lib.asserts.assertMsg (missingShellHooks == [ ])
  "Hjem hooks have no command or shellHooks entry: ${lib.strings.concatStringsSep ", " missingShellHooks}";
assert lib.asserts.assertMsg (unusedShellHooks == [ ])
  "Hjem shellHooks entries have no matching commandless manifest hook: ${lib.strings.concatStringsSep ", " unusedShellHooks}";
(pkgs.linkFarm "hjem-home" {
  "bin/hjem" = lib.meta.getExe inputs.hjem.packages.${pkgs.stdenv.hostPlatform.system}.hjem;
  "manifest.json" = writeText "hjem-manifest.json" (lib.strings.toJSON manifest);
  "hooks.json" = writeText "hjem-hooks.json" (lib.strings.toJSON hooks);
  "generators.json" = ../../generators.json;
}).overrideAttrs
  { inherit passthru; }
