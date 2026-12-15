{
  config,
  inputs,
  ...
}:
{
  _class = "flake";

  flake = {
    nixosModules.default = {
      imports = [
        ../../systems/modules/nixos
        inputs.ai-source.nixosModules.default
        inputs.catppuccin.nixosModules.catppuccin
        "${inputs.source-toshy}/nix/nixos-module.nix"
        inputs.tweezle.nixosModules.default
        inputs.determinate.nixosModules.default
        inputs.nixcord.nixosModules.nixcord
        inputs.vicinae.nixosModules.default
      ];
      _module.args = { inherit inputs; };
    };
    nixosConfigurations.nixos = inputs.nixpkgs.lib.nixosSystem {
      modules = [
        ../../systems/hosts/linux/configuration.nix
        config.flake.nixosModules.default
        inputs.sops-nix.nixosModules.sops
      ];
    };
  };
}
