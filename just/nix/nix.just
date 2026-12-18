import '../module.just'
import 'ensure.just'
# List, group, and build named flake checks
mod checks
# Evaluate flake outputs and manage the CI build cache
mod ci

# Evaluate every flake output without building package derivations.
[group('check')]
check: (_doctor 'fmt') ci::_eval-system
    nix flake check --all-systems --keep-going --no-build --no-eval-cache

# Preview Tack pins, or run a command such as `just nix pins update toshy`
[group('dev')]
pins command="look" *args: (_doctor 'nix')
    TACK_NIX_CONF_TOKENS="${TACK_NIX_CONF_TOKENS:-1}" nix run {{ quote(if command == "update" { ['.#update-pins', '--', args] } else { ['.#tack', '--', command, args] }) }}

# Update selected Tack pins or groups, or all moving pins
[arg('inputs', help='Pin or group names, e.g. channels or shell')]
[group('dev')]
update *inputs: (pins 'update' inputs)

# Cache the expensive outputs of the active generation, without rebuilding
[group('dev')]
[macos]
cache-darwin:
    /bin/bash tools/setup/darwin/cache.sh

# Install Nix and activate the Linux user environment through Hjem
[default]
[group('apply')]
install: (_doctor 'nix') _ensure
    if [[ {{ quote(host_os) }} == macos || -e /etc/NIXOS ]]; then
      printf '%s\n' 'The system owns these tools, use just apply to rebuild them.'
      exit 0
    fi
    {{ just_command }} hjem
