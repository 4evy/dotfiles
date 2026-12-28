import '../module.just'

set default-list
# Preview pending Hjem-managed home changes
[group('apply')]
diff: (_doctor 'home')
    bun {{ quote(repo_dir / 'home/deploy/apply.ts') }} diff

# Replace local TCC decisions and reconcile declared permission preferences
[group('apply')]
[macos]
[positional-arguments]
permissions *args:
    # Keep the tools rooted while sudo is waiting for credentials
    tools="${0%/*}/tools"
    nix build --no-write-lock-file --out-link "$tools" \
      {{ quote(repo_dir + '#dotfiles-permissions') }}
    sudo /usr/bin/env DOTFILES_REPO={{ quote(repo_dir) }} \
      "$tools/bin/dotfiles-permissions" --user "$(id -un)" "$@"

# Apply Helium extensions, settings, and the Catppuccin Custom themes
[group('apply')]
helium: (_doctor 'reconcile')
    readonly helium_quit_attempts=30
    readonly helium_quit_poll_seconds=1
    if [[ {{ quote(host_os) }} == macos ]]; then
      helium_process=(-f '^/Applications/(Nix Apps/)?Helium[.]app/Contents/MacOS/Helium([[:space:]]|$)')
      if pgrep "${helium_process[@]}" >/dev/null; then
        osascript -e 'tell application "Helium" to quit'
      fi
    else
      helium_process=(-x helium)
      pkill -TERM "${helium_process[@]}" || true
    fi
    for ((attempt = 1; attempt <= helium_quit_attempts; attempt++)); do
      pgrep "${helium_process[@]}" >/dev/null || break
      sleep "$helium_quit_poll_seconds"
    done
    if pgrep "${helium_process[@]}" >/dev/null; then
      echo 'Helium did not quit; profile settings cannot be applied' >&2
      exit 1
    fi
    uv run --no-project --script home/applications/helium/apply.py
