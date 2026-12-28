{
  lib,
  bun,
  callPackage,
  tack,
  writeShellApplication,
}:
let
  binaryPinPackage = callPackage ./script.nix { };

  localWorkspace = lib.meta.getExe (writeShellApplication {
    name = "update-dotfiles-workspace";
    text = "exec ${lib.meta.getExe bun} install --ignore-scripts --lockfile-only";
  });

  updatePins = writeShellApplication {
    name = "update-pins";
    passthru.updateScript = pins [ "resolver" ];
    runtimeInputs = [
      tack
      bun
    ];
    text = ''
      tack update "$@"
      # Only updates that include the AI source need workspace synchronization
      selected=all
      for input in "$@"; do
        case "$input" in
          -h|--help) exit 0 ;;
          --exclude=*)
            if [[ ,''${input#*=}, == *,ai,* || ,''${input#*=}, == *,ai-source,* ]]; then exit 0; fi ;;
          -*) ;;
          ai|ai-source) selected=ai ;;
          *) if [[ $selected == all ]]; then selected=other; fi ;;
        esac
      done
      if [[ $selected == other ]]; then exit 0; fi
      if [[ ! -d node_modules/@dotfiles/core ]]; then
        bun install --ignore-scripts --frozen-lockfile
      fi
      exec bun run sync:omp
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
  inherit localWorkspace pins;
  update-pins = updatePins;
  update-bun = binaryPinPackage "bun";
  update-helium-darwin = binaryPinPackage "helium-darwin";
  update-mitos = binaryPinPackage "mitos";

  /**
    Attach a Tack updater without replacing existing passthru attributes

    # Inputs
    `names`: Owning pins or groups
    `package`: Derivation to override

    # Type
    `withInputs :: [String] -> Derivation -> Derivation`

    # Examples
    `(withInputs [ "nixpkgs-unstable" ] kanata).updateScript` returns `pins [ "nixpkgs-unstable" ]`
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
}
