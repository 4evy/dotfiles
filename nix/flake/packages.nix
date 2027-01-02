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
        inherit (dotfilesPackageUpdaters)
          update-bun
          update-helium-darwin
          update-mitos
          update-pins
          ;
        inherit (pkgs)
          bun
          bun2nix
          dotfiles-applications
          dotfiles-homebrew
          dotfiles-workstation
          discord-phoenix-sunbird
          equicord-settings
          sunbird-plugins
          helium-browser
          mitos
          jj-patched
          kanata
          nib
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
              (dotfilesPackageUpdaters.pins (
                [
                  "eupkgs"
                  "ai"
                  "source-jj"
                  "nixpkgs-unstable"
                  "tweezle"
                  "nixcord"
                ]
                ++ lib.lists.optional isDarwin "source-karabiner-vhid-package"
              ))
              pkgs.mitos.updateScript
            ]
            ++ lib.lists.optional isDarwin pkgs.helium-browser.updateScript
          );
          paths =
            lib.lists.optional (!isLinux || selection.fedora.helium) pkgs.helium-browser
            ++ [
              pkgs.jj-patched
              pkgs.kanata
              pkgs.mitos
              pkgs.tweezle
              pkgs.yt-dlp-script
            ]
            ++ lib.lists.optional isLinux aiTools.ghidra-suite
            ++ lib.lists.optionals (isLinux && selection.fedora.discord) [
              pkgs.discord-phoenix-sunbird
              # The user desktop entry invokes the packaged discord-equicord command
              dotfiles-workstation
              pkgs.nixcord-discord
            ]
            ++ lib.lists.optional (isLinux && selection.fedora.helium) (lib.meta.hiPrio helium-configured);
        };
        inherit (aiTools)
          ai-tools
          ai-javascript
          farstep
          farstep-desktop
          farstep-service
          ;
        ai-configs = dotfilesPackageUpdaters.withInputs [ "ai" ] (
          let
            hostFile = builtins.getEnv "HJEM_AI_HOST_FILE";
          in
          inputs.ai.lib.mkConfigs {
            inherit system;
            host = lib.attrsets.optionalAttrs (hostFile != "") (lib.trivial.importJSON hostFile);
            overrides.".codex/config.toml" = lib.trivial.importJSON ../../home/data/codex/config.json;
          }
        );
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
            [
              "nixpkgs"
              "source-nib"
            ]
            ++ lib.lists.optionals isDarwin [
              "nixpkgs-unstable"
              "raycast"
            ]
          );
          paths =
            lib.attrsets.attrValues {
              inherit (pkgs)
                deadnix
                nib
                nix-output-monitor
                nix-tree
                nixfmt
                statix
                tack
                ;
            }
            ++ lib.lists.optional isLinux pkgs.nh
            # Reuse unstable-small instead of importing it again in Raycast
            ++ lib.lists.optionals isDarwin [
              (pkgs.unstable.callPackage (inputs.raycast + "/nix/package.nix") { })
              (pkgs.unstable.callPackage (inputs.raycast + "/nix/manager.nix") { })
            ];
        };
      }
      // lib.attrsets.optionalAttrs isDarwin {
        inherit (pkgs)
          arctis-volume-keys
          dotfiles-keyboard
          dotfiles-permissions
          nh
          ;
      }
      // lib.attrsets.optionalAttrs isLinux {
        dotfiles-user-tools = buildEnv {
          name = "dotfiles-user-tools";
          passthru.updateScript = dotfilesPackageUpdaters.sequence "update-dotfiles-user-tools" [
            (dotfilesPackageUpdaters.pins [ "channels" ])
            pkgs.bun.updateScript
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
