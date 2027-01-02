{
  config,
  inputs,
  ...
}:
{
  _class = "flake";

  imports = [ inputs.darwin.flakeModules.default ];

  flake = {
    darwin.modules.default = {
      imports = [
        ../../systems/modules/darwin
        # ndw uses determinateNix.customSettings instead of nix.settings
        # The source module takes the release packages from pkgs.aiTools
        inputs.ai-source.darwinModules.default
        inputs.nixcord.darwinModules.nixcord
      ];
      _module.args = { inherit inputs; };
    };
    darwin.configurations.evy = inputs.darwin.lib.darwin.system {
      modules = [
        config.flake.darwin.modules.default
        ../../systems/hosts/macos/configuration.nix
      ];
    };
    # Upstream nh looks up the build through the nix-darwin namespace
    darwinConfigurations.evy = config.flake.darwin.configurations.evy;
  };
}
