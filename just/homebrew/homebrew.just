import '../module.just'

set default-list
# Check that Homebrew can read every Brewfile entry
[env('HOMEBREW_NO_AUTO_UPDATE', '1')]
[group('check')]
check:
    brew bundle list --file Brewfile --all >/dev/null
