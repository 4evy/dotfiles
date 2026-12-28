{
  description = "My dotfiles";

  outputs =
    args:
    let
      locked = import ./.tack;
      resolved = if args ? tackOverrides then locked { overrides = args.tackOverrides; } else locked;
      pins = resolved // {
        # Use the same entry point as ai-prebuilt.tar.gz without a moving URL
        ai =
          let
            inherit (resolved._meta) ai-source ai-cache;
          in
          if ai-source.tag != ai-cache.tag then
            throw "AI source and cache releases differ; run `tack update ai`"
          else
            import (resolved.ai-source + "/tools/nix/flake/release.nix") {
              source = resolved.ai-source;
              # Read the locked manifest during evaluation, without IFD
              cache = resolved.nixpkgs.lib.trivial.importJSON (
                builtins.fetchurl {
                  name = "ai-cache";
                  inherit (ai-cache) url sha256;
                }
              );
            };
      };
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
