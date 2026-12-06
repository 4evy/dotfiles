{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib.attrsets)
    attrNames
    attrValues
    catAttrs
    mergeAttrsList
    ;
  inherit (pkgs) eupkgs stdenv unstable;
  inherit (unstable)
    luaPackages
    nh
    openssh_hpn
    ;
  packages = import ../../../nix/lib/linux-packages.nix { inherit pkgs; };
  sdks = import ../../../nix/dev/linux-sdks.nix { inherit pkgs; };
  systemSDKs = map (name: sdks.${name}) config.local.development.systemSDKs;
in
{
  _class = "nixos";

  options.local.development.systemSDKs = lib.options.mkOption {
    type = lib.types.listOf (lib.types.enum (attrNames sdks));
    default = [ ];
    example = [ "rust" ];
    description = ''
      SDKs to install for system-wide use, including offline builds and
      editors launched outside a project shell. Each SDK is also available
      on Linux with `nix develop .#<name>` from this checkout.
    '';
  };

  config = {
    programs = {
      ai.enable = true;

      nh = {
        enable = true;
        package = nh;
      };

      # Select the HPN implementation for both the client and the server;
      # installing it as an extra package leaves the NixOS modules on OpenSSH.
      ssh.package = openssh_hpn;
    };

    environment.systemPackages = attrValues (
      packages "nixos"
      // mergeAttrsList (catAttrs "packages" systemSDKs)
      // {
        hjem = inputs.hjem.packages.${stdenv.hostPlatform.system}.hjem;
        inherit (inputs.self.packages.${stdenv.hostPlatform.system}) ghidra-suite;
        inherit (pkgs)
          mitos
          jj-patched
          theme-run
          dotfiles-workstation
          dotool
          ;
        inherit (luaPackages) luacheck;
        inherit (eupkgs) yt-dlp-script;
      }
    );

    environment.sessionVariables = mergeAttrsList (catAttrs "env" systemSDKs);
  };
}
