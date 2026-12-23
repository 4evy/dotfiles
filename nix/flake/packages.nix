{
  inputs,
  lib,
  ...
}:
{
  _class = "flake";

  perSystem =
    { pkgs, ... }:
    let
      inherit (pkgs)
        aiTools
        buildEnv
        dotfilesPackageUpdaters
        dotfiles-workstation
        helium-configured
        stdenv
        ;
      inherit (stdenv.hostPlatform) isDarwin isLinux system;
      selection = import ../../data/nix/applications.nix;
    in
    {
      packages = {
        update-pins = dotfilesPackageUpdaters.updatePins;
        update-mitos = dotfilesPackageUpdaters.binaryPinPackage "mitos";
        update-bun = dotfilesPackageUpdaters.binaryPinPackage "bun";
        update-helium-darwin = dotfilesPackageUpdaters.binaryPinPackage "helium-darwin";
        inherit (pkgs)
          bun
          bun2nix
          dotfiles-workstation
          dotfiles-typescript-tools
          discord-phoenix-sunbird
          equicord-settings
          sunbird-plugins
          helium-browser
          mitos
          jj-patched
          kanata-with-cmd
          rex
          super-engineering
          tack
          tweezle
          yt-dlp-script
          ;
        dotfiles-apps = buildEnv {
          name = "dotfiles-apps";
          passthru.updateScript = dotfilesPackageUpdaters.sequence "update-dotfiles-apps" (
            [
              (dotfilesPackageUpdaters.pins [
                "eupkgs"
                "ai"
                "source-jj"
                "patches"
                "tweezle"
                "nixcord"
              ])
              (dotfilesPackageUpdaters.binaryPin "mitos")
            ]
            ++ lib.lists.optionals isDarwin [
              (dotfilesPackageUpdaters.binaryPin "helium-darwin")
            ]
          );
          paths =
            lib.attrsets.attrValues (
              {
                inherit (pkgs)
                  mitos
                  jj-patched
                  kanata-with-cmd
                  tweezle
                  yt-dlp-script
                  ;
              }
              // lib.attrsets.optionalAttrs (!isLinux || selection.fedora.helium) {
                inherit (pkgs) helium-browser;
              }
            )
            ++ lib.lists.optional isLinux aiTools.ghidra-suite
            ++ lib.lists.optionals isLinux (
              lib.attrsets.attrValues (
                lib.attrsets.optionalAttrs selection.fedora.helium {
                  helium-configured = lib.meta.hiPrio helium-configured;
                }
                // lib.attrsets.optionalAttrs selection.fedora.discord {
                  inherit (pkgs) discord-phoenix-sunbird nixcord-discord;
                  # The user desktop entry invokes the packaged discord-equicord command
                  inherit dotfiles-workstation;
                }
              )
            );
        };
        inherit (aiTools)
          ai-tools
          ai-javascript
          farstep
          farstep-desktop
          farstep-service
          ;
        ai-configs = inputs.self.lib.aiConfigs (lib.strings.toJSON { inherit system; });
        # Keep the proprietary runtime local without recompiling Farstep
        farstep-with-sky = pkgs.symlinkJoin {
          name = "farstep-with-sky";
          paths = [ aiTools.farstep ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          postBuild = ''
            ln -s ${aiTools.farstep-sky} "$out/share/farstep/sky"
            for command in farstep farstep-desktop; do
              wrapProgram "$out/bin/$command" --set FARSTEP_SKY_RUNTIME ${aiTools.farstep-sky}
            done
          '';
          inherit (aiTools.farstep) meta;
          passthru.updateScript = aiTools.farstep.updateScript;
        };
        default = dotfiles-workstation;
        dotfiles-nix-tools = buildEnv {
          name = "dotfiles-nix-tools";
          passthru.updateScript = dotfilesPackageUpdaters.pins (
            [ "nixpkgs" ]
            ++ lib.lists.optionals isDarwin [
              "nixpkgs-unstable"
              "raycast"
            ]
          );
          paths =
            lib.attrsets.attrValues {
              inherit (pkgs)
                deadnix
                nil
                nix-output-monitor
                nix-tree
                nixd
                nixfmt
                statix
                tack
                ;
            }
            ++ lib.lists.optional isLinux pkgs.nh
            ++ lib.lists.optionals isDarwin (
              lib.attrsets.attrValues {
                inherit (inputs.raycast.packages.${system}) raycast raycast-manager;
              }
            );
        };
      }
      // lib.attrsets.optionalAttrs isDarwin {
        inherit (pkgs) dotfiles-permissions;
      }
      // lib.attrsets.optionalAttrs isLinux {
        dotfiles-user-tools = buildEnv {
          name = "dotfiles-user-tools";
          passthru.updateScript = dotfilesPackageUpdaters.sequence "update-dotfiles-user-tools" [
            (dotfilesPackageUpdaters.pins [ "channels" ])
            (dotfilesPackageUpdaters.binaryPin "bun")
          ];
          paths = import ../../home/deploy/nix/packages.nix { inherit pkgs; };
          extraOutputsToInstall = [ "man" ];
        };
        # Update the console together with the NixOS module that configures it
        kmscon = dotfilesPackageUpdaters.withInputs [ "nixpkgs" ] pkgs.kmscon;
        libtsm = dotfilesPackageUpdaters.withInputs [ "nixpkgs" ] pkgs.libtsm;
        # CI tools use the same channels as the workstation
        inherit (pkgs) deadnix nixfmt yazi;
        inherit (pkgs.unstable)
          bluebuild
          cargo
          cosign
          skopeo
          ;
        inherit (pkgs)
          nixcord-discord
          helium-configured
          hyper-window-tiling-gnome
          hyper-window-tiling-kde
          nix-gl-host
          solaar
          super-engineering-native
          toshy-runtime
          ;
      };
    };
}
