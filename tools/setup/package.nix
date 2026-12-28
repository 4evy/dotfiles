{
  dotfilesPackageUpdaters,
  lib,
  unstable,
  writeShellApplication,
  writers,
}:
let
  homebrewSource = import ../../data/homebrew/source.nix { inherit lib; };
  inherit (dotfilesPackageUpdaters) withInputs;
in
{
  dotfiles-applications = withInputs [ "nixpkgs-unstable" ] (
    writers.makePythonWriter unstable.python315 unstable.python315Packages
      unstable.buildPackages.python315Packages
      "/bin/dotfiles-applications"
      {
        libraries = [ unstable.python315Packages.tomlkit ];
        makeWrapperArgs = [
          "--set"
          "DOTFILES_RUSTDESK_OPTIONS"
          "${../../data/rustdesk/options.json}"
        ];
      }
      (
        lib.strings.removePrefix "#!/usr/bin/env -S uv run --no-project --script\n" (
          lib.trivial.readFile ./applications.py
        )
      )
  );

  dotfiles-homebrew = withInputs [ "nixpkgs" ] (writeShellApplication {
    name = "dotfiles-homebrew";
    bashOptions = [ ];
    text = ''
      export DOTFILES_REPO="''${DOTFILES_REPO-${homebrewSource}}"
      ${lib.trivial.readFile ./homebrew.sh}
    '';
    meta.mainProgram = "dotfiles-homebrew";
  });
}
