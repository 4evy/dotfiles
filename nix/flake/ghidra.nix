{ inputs, lib, ... }:
{
  _class = "flake";

  perSystem =
    { pkgs, system, ... }:
    let
      # Share Darwin's SDK and compiler closure; keep Linux source builds pinned
      darwinPkgs = inputs.nixpkgs.legacyPackages.${system};
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      upstream =
        if isDarwin then
          import inputs.ghidra-nix { pkgs = darwinPkgs; }
        else
          inputs.ghidra-nix.packages.${system};
      # Evaluate the portable module only for packages, not home activation
      profile = inputs.ai.inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = [
          inputs.ghidra-nix.homeManagerModules.default
          {
            _module.args.ghidraPkgs = lib.modules.mkIf isDarwin darwinPkgs;
            home = {
              # This package-only profile uses the host's unstable Nixpkgs
              enableNixpkgsReleaseCheck = false;
              homeDirectory = "/var/empty";
              stateVersion = "26.05";
              username = "ghidra";
            };
            manual.manpages.enable = false;
            programs.ghidra.enable = true;
          }
        ];
      };
      inherit (profile.config) home;
      ghidra = profile.config.programs.ghidra;
      # Allow time for the backend and then the stdio protocol handshake
      startupTimeout = ghidra.ai.backend.startupTimeout + 30;
    in
    {
      packages = {
        ghidra = ghidra.package;
        inherit (upstream) ghidra-mcp ghidra-mcp-bridge ghidra-mcp-headless;
        ghidra-suite = pkgs.buildEnv {
          name = "ghidra-suite";
          paths = lib.lists.remove home.sessionVariablesPackage home.packages;
          meta.mainProgram = "ghidra";
          passthru = {
            updateScript = pkgs.dotfilesPackageUpdaters.flakeInputs [ "ghidra-nix" ];
            aiHost.ghidraBridge = ghidra.ai.enabledServers.ghidra.command;
            aiOverrides = {
              ".codex/config.toml".mcp_servers.ghidra.startup_timeout_sec = startupTimeout;
              ".config/opencode/opencode.json".mcp.servers.ghidra.timeout.catalog = startupTimeout * 1000;
            };
          };
        };
      };
    };
}
