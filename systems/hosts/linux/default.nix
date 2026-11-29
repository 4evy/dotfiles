{
  inputs,
  nixosModule,
  ...
}:
{
  nixos = inputs.nixpkgs.lib.nixosSystem {
    modules = [
      ./configuration.nix
      nixosModule
      inputs.sops-nix.nixosModules.sops
    ];
  };
}
