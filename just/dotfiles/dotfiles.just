import '../module.just'

set default-list
# Preview pending Hjem-managed home changes
[group('setup')]
diff: (_doctor 'apply')
    bun {{ quote(repo_dir / 'home/deploy/apply.ts') }} diff

# Activate the complete Hjem-managed home generation
[group('setup')]
apply: (_doctor 'apply')
    bun {{ quote(repo_dir / 'home/deploy/apply.ts') }} apply

# Apply Helium extensions, settings, and the Catppuccin Custom themes
[group('setup')]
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
    bun home/applications/helium/apply.ts
