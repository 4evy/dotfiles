{
  description = "My dotfiles";

  outputs =
    args:
    let
      pins = import ./.tack { overrides = args.tackOverrides or { }; };
      # flake-parts projects per-system inputs from self.inputs
      self = args.self // {
        inputs = pins;
      };
    in
    pins.flake-parts.lib.mkFlake {
      inputs = pins // {
        inherit self;
      };
    } ./nix/flake;
}
