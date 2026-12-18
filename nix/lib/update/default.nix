{
  lib,
  bash,
  bun,
  bun2nix,
  deadnix,
  gh,
  nixfmt,
  tack,
  writeShellApplication,
  writers,
}:
let
  # The repository formats Python separately from the writer's 79-column check
  writerOptions.flakeIgnore = [ "E501" ];
  updateBinaryPins = writers.writePython3Bin "update-binary-pins" writerOptions ./pins.py;

  /**
    Package the updater for a binary pin owned by this repository

    # Inputs
    `name`: binary pin name, such as `"bun"`, `"mitos"` or `"helium-darwin"`

    # Type
    `binaryPinPackage :: String -> Derivation`

    # Examples
    `(binaryPinPackage "bun").meta.mainProgram` returns `"update-bun"`
  */
  binaryPinPackage =
    name:
    let
      program = "update-${name}";
      application = writeShellApplication {
        name = program;
        passthru.updateScript = lib.meta.getExe application;
        runtimeInputs = [ gh ];
        text = ''
          exec ${lib.meta.getExe updateBinaryPins} ${lib.strings.escapeShellArg name} "$@"
        '';
      };
    in
    application;

  /**
    Update the Tack pins or groups named in `names`

    # Type
    `pins :: [String] -> [String]`

    # Examples
    `pins [ "channels" ]` returns `[ "/nix/store/…/bin/tack" "update" "channels" ]`
  */
  pins =
    names:
    [
      (lib.meta.getExe tack)
      "update"
    ]
    ++ names;
in
{
  inherit binaryPinPackage pins;

  /**
    Attach a Tack updater without replacing existing passthru attributes

    # Inputs
    `names`: Owning pins or groups
    `package`: Derivation to override

    # Type
    `withInputs :: [String] -> Derivation -> Derivation`

    # Examples
    `(withInputs [ "patches" ] kanata).updateScript` returns `pins [ "patches" ]`
  */
  withInputs =
    names: package:
    package.overrideAttrs (old: {
      passthru = (old.passthru or { }) // {
        updateScript = pins names;
      };
    });

  /**
    Make an updater with the given name that runs scripts or argv lists in order

    # Type
    `sequence :: String -> [(String | [String])] -> String`

    # Examples
    `sequence "update-all" [ [ "/bin/echo" "done" ] ]` returns the path to
    `update-all`, which prints `done`
  */
  sequence =
    name: scripts:
    lib.meta.getExe (writeShellApplication {
      inherit name;
      text = lib.strings.concatMapStringsSep "\n" (
        script: lib.strings.escapeShellArgs (lib.lists.toList script)
      ) scripts;
    });

  # Local packages share the root workspace's actual dependency lock and cache
  localWorkspace = lib.meta.getExe (writeShellApplication {
    name = "update-dotfiles-workspace";
    runtimeInputs = [
      bun
      deadnix
    ];
    text = ''
      bun install --ignore-scripts --lockfile-only
      BUN_NIX_BUN2NIX=${lib.meta.getExe bun2nix} \
        BUN_NIX_NIXFMT=${lib.meta.getExe nixfmt} \
        ${lib.meta.getExe bash} ${../../../tools/bun/generate-nix.sh}
    '';
  });

  /**
    Make an updater for a binary pin owned by this repository

    # Type
    `binaryPin :: String -> String`

    # Examples
    `binaryPin "bun"` returns the path to `update-bun`
  */
  binaryPin = name: lib.meta.getExe (binaryPinPackage name);
}
