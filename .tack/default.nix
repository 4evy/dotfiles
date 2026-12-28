# tack-resolver: patched patchedDiff tag version signedBy groups archive defaultType nestedGroups topFollows public flakeInputs
# Load Tack's resolver from the same lock as the pins it resolves
let
  inherit (builtins.fromJSON (builtins.readFile ./pins.lock.json)) resolver;
  # Match Tack's public GitHub fetcher so a warm store needs no Git cache
  tack = builtins.fetchTarball {
    url = "https://github.com/${resolver.owner}/${resolver.repo}/archive/${resolver.rev}.tar.gz";
    sha256 = resolver.narHash;
  };
in
import "${tack}/.tack" { resolverDir = ./.; }
