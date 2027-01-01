import '../module.just'
import 'clean.just'

set default-list

# Check one workflow's commands, or every workflow when omitted
[arg('profile', pattern=['install', 'build', 'apply', 'reconcile', 'home', 'records', 'sops', 'shell', 'spectrum', 'fmt', 'lint', 'bun', 'nix', 'watch', 'check', 'all'], help='Workflow to check')]
[group('system')]
doctor profile='all': (_doctor profile)
