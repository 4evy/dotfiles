# tack-resolver: patched patchedDiff tag version signedBy groups archive defaultType nestedGroups topFollows public flakeInputs
# Load Tack's resolver from the same lock as the pins it resolves
let
  inherit (builtins.fromJSON (builtins.readFile ./pins.lock.json)) resolver;
  tack = fetchTree {
    inherit (resolver)
      type
      owner
      repo
      rev
      narHash
      ;
  };
in
import "${tack}/.tack" { resolverDir = ./.; }
