{
  pkgs,
  inputs,
  environment ? { },
}:
let
  inherit (pkgs)
    dotfilesPackageUpdaters
    lib
    linkFarm
    stdenv
    writeText
    writeShellApplication
    ;

  /**
    Read the provided runtime environment, treating empty values as missing

    # Type
    `configured :: String -> String -> String`

    # Examples
    If `HOME` is unset, `configured "HOME" "/Users/evy"` returns `"/Users/evy"`
  */
  configured =
    name: fallback:
    let
      value = environment.${name} or "";
    in
    if value != "" then value else fallback;
  platform = configured "HJEM_PLATFORM" (if stdenv.hostPlatform.isDarwin then "darwin" else "linux");
  os = if platform == "nixos" then "linux" else platform;
  home = configured "HOME" (if os == "darwin" then "/Users/evy" else "/var/home/evy");
  repository = configured "HJEM_WORKING_TREE" (
    if os == "darwin" then "/Users/evy/Developer/dotfiles" else "/var/home/evy/dotfiles"
  );
  discordData =
    if os == "darwin" then
      "${home}/Library/Application Support/libdiscord"
    else
      "${configured "XDG_DATA_HOME" "${home}/.local/share"}/discord-phoenix";
  sunbirdHome = configured "PHOENIX_HOME" "${configured "LIBDISCORD_DATA_DIR" discordData}/sunbird";
  brewPrefix = configured "HOMEBREW_PREFIX" (
    if os == "darwin" then "/opt/homebrew" else "/home/linuxbrew/.linuxbrew"
  );
  metadata = import ../../manifest.nix { inherit lib; };
  inherit (import ../../../data/nix/applications.nix) fedora;
  selected = entry: platform != "linux" || !(entry ? application) || fedora.${entry.application};

  /**
    Check whether an inventory entry applies to the selected platform

    # Type
    `enabled :: { systems?: [String], ... } -> Bool`

    # Examples
    `enabled { }` returns `true` because no platform restriction was supplied
  */
  enabled = entry: !(entry ? systems) || lib.lists.elem os entry.systems;

  /**
    Find the first path for a name in the supplied host `PATH`

    # Type
    `commandPath :: String -> (String | Null)`

    # Examples
    With `PATH = "/usr/bin"` on macOS, `commandPath "ssh"` returns `"/usr/bin/ssh"`
  */
  commandPath =
    name:
    lib.lists.findFirst lib.trivial.pathExists null (
      lib.lists.map (directory: "${directory}/${name}") (
        lib.lists.filter (directory: directory != "") (lib.strings.splitString ":" (environment.PATH or ""))
      )
    );

  /**
    Expand public deployment markers using the selected host paths

    # Type
    `substitute :: String -> String`

    # Examples
    With `home = "/Users/evy"`, `substitute "@HOME@/.config"` returns
    `"/Users/evy/.config"`
  */
  substitute =
    lib.strings.replaceStrings
      [ "@HOME@" "@REPOSITORY@" "@OS@" "@HOMEBREW_PREFIX@" ]
      [ home repository os brewPrefix ];

  /**
    Read and expand a text source relative to `home/files`

    # Type
    `sourceText :: { source: String, ... } -> String`

    # Examples
    `sourceText { source = ".zshrc"; }` returns the rendered Zsh configuration
  */
  sourceText = entry: substitute (lib.trivial.readFile (../../files + "/${entry.source}"));
  normalizeFile = import ./file/entry.nix { inherit lib; };

  /**
    Build a Hjem entry from a public source file, directory, or symlink recipe

    # Type
    `fileEntry :: AttrSet -> AttrSet`

    # Examples
    `(fileEntry { source = ".zshrc"; target = ".zshrc"; }).target` is `".zshrc"`
  */
  fileEntry =
    entry:
    normalizeFile entry (
      if entry.symlink or false then
        {
          source =
            let
              destination = lib.strings.trim (sourceText entry);
            in
            if lib.strings.hasPrefix "/" destination then
              destination
            else
              "${dirOf "${home}/${entry.target}"}/${destination}";
        }
      else if lib.filesystem.pathIsDirectory (../../files + "/${entry.source}") then
        # Keep module siblings together when runtimes resolve symlink targets
        { source = ../../files + "/${entry.source}"; }
      else
        { text = sourceText entry; }
    );
  fileGroups = lib.lists.partition (entry: entry.nixGenerated or false) (
    lib.lists.filter selected metadata.files
  );
  static = lib.lists.filter (
    entry:
    enabled entry
    # Target-host PATH probes intentionally make impure evaluation depend on
    # installed host tools rather than the source revision alone
    && (!(entry ? requireCommand) || commandPath entry.requireCommand != null)
  ) fileGroups.wrong;
  applicationFiles = import ./files.nix {
    inherit
      pkgs
      inputs
      home
      repository
      os
      sunbirdHome
      environment
      commandPath
      ;
    includeEquicord = platform == "linux" && fedora.discord;
    includeSunbird = selected { application = "discord"; };
    # An empty systems list has always meant all platforms for templates
    entries = lib.lists.filter (entry: (entry.systems or [ ]) == [ ] || enabled entry) fileGroups.right;
  };
  shellHooks = import ./hooks.nix {
    inherit
      pkgs
      os
      brewPrefix
      sunbirdHome
      ;
  };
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
      command =
        if entry ? command then
          lib.lists.map substitute entry.command
        else
          [
            (lib.meta.getExe (
              writeShellApplication (
                {
                  name = "hjem-hook-${name}";
                  # Optional apps and host/session tools still come from PATH
                  inheritPath = true;
                  passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;
                  bashOptions = [
                    "errexit"
                    "nounset"
                  ];
                }
                // shellHooks.${name}
              )
            ))
          ];
    in
    {
      inherit name command;
      onchange = entry.onChange or false;
      inputs = lib.lists.map substitute (entry.inputs or [ ]);
    }
  ) (lib.lists.filter (entry: enabled entry && selected entry) metadata.hooks);
  manifest = writeText "hjem-manifest.json" (
    lib.strings.toJSON (
      import ./manifest.nix {
        inherit pkgs inputs home;
        files =
          lib.lists.map fileEntry static
          ++ applicationFiles
          ++ import ./externals.nix {
            inherit inputs lib os;
          };
      }
    )
  );
  hookMetadata = writeText "hjem-hooks.json" (lib.strings.toJSON hooks);
in
assert lib.asserts.assertMsg (
  home != "" && lib.strings.hasPrefix "/" home
) "Hjem requires an absolute home directory";
assert lib.asserts.assertMsg (
  repository != "" && lib.strings.hasPrefix "/" repository
) "Hjem requires an absolute checkout path";
assert lib.asserts.assertMsg (missingShellHooks == [ ])
  "Hjem hooks have no command or shellHooks entry: ${lib.strings.concatStringsSep ", " missingShellHooks}";
assert lib.asserts.assertMsg (unusedShellHooks == [ ])
  "Hjem shellHooks entries have no matching commandless manifest hook: ${lib.strings.concatStringsSep ", " unusedShellHooks}";
(linkFarm "hjem-home" {
  "manifest.json" = manifest;
  "hooks.json" = hookMetadata;
  "generators.json" = ../../generators.json;
}).overrideAttrs
  {
    passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;
  }
