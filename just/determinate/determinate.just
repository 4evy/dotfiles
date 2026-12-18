import '../module.just'
import '../nix/ensure.just'
# Repair Nix expression hashes
mod fix

set default-list
# Show the installed distribution, enabled features, and daemon status
[group('system')]
status: (_doctor 'nix') _ensure
    nix --version
    determinate-nixd version
    determinate-nixd status

# Upgrade installer-managed Determinate Nix (NixOS uses the Tack pin)
[confirm('Upgrade this installer-managed Determinate Nix installation?')]
[group('system')]
upgrade: (_doctor 'nix') _ensure
    : {{ assert(!path_exists('/etc/NIXOS'), 'NixOS manages Determinate declaratively; update the determinate pin and rebuild instead.') }}
    sudo determinate-nixd upgrade
