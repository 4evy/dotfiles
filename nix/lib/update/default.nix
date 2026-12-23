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
  pythonSource = import ../python-source.nix { inherit lib; };
  updateBinaryPins = writers.writePython3Bin "update-binary-pins" writerOptions (
    pythonSource ./pins.py
  );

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

  updatePins = writeShellApplication {
    name = "update-pins";
    runtimeInputs = [
      tack
      gh
      bun
    ];
    text = ''
      # Only the AI flake needs release discovery and workspace synchronization
      selected=all
      for input in "$@"; do
        case "$input" in
          -h|--help) exec tack update "$@" ;;
          --exclude=*)
            if [[ ,''${input#*=}, == *,ai,* ]]; then exec tack update "$@"; fi ;;
          -*) ;;
          ai) selected=ai ;;
          *) if [[ $selected == all ]]; then selected=other; fi ;;
        esac
      done
      if [[ $selected == other ]]; then exec tack update "$@"; fi
      if [[ ! -d node_modules/@dotfiles/core ]]; then
        bun install --ignore-scripts --frozen-lockfile
      fi
      bun tools/renovate/omp.ts --update-ai "$@"
      exec ${localWorkspace}
    '';
  };

  /**
    Update the Tack pins or groups named in `names`

    # Type
    `pins :: [String] -> [String]`

    # Examples
    `pins [ "channels" ]` returns `[ "/nix/store/…/bin/tack" "update" "channels" ]`
  */
  pins =
    names:
    if lib.lists.elem "ai" names then
      [ (lib.meta.getExe updatePins) ] ++ names
    else
      [
        (lib.meta.getExe tack)
        "update"
      ]
      ++ names;
in
{
  inherit
    binaryPinPackage
    localWorkspace
    pins
    updatePins
    ;

  /**
    Attach a Tack updater without replacing existing passthru attributes

    # Inputs
    `names`: Owning pins or groups
    `package`: Derivation to override

    # Type
    `withInputs :: [String] -> Derivation -> Derivation`

    # Examples
    `(withInputs [ "source-kanata" ] kanata).updateScript` returns `pins [ "source-kanata" ]`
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

  /**
    Make an updater for a binary pin owned by this repository

    # Type
    `binaryPin :: String -> String`

    # Examples
    `binaryPin "bun"` returns the path to `update-bun`
  */
  binaryPin = name: lib.meta.getExe (binaryPinPackage name);
}
