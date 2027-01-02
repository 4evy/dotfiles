{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs) coreutils;
  # The public release omits the separately licensed Sky runtime
  skyRuntime = toString pkgs.aiTools.farstep-sky;

  jaq = lib.meta.getExe pkgs.jaq;
  pythonSource = import ../../../nix/lib/python-source.nix { inherit lib; };
  # The pinned MCP dependency tree includes Jedi, which Nixpkgs disables on 3.15
  affinity = pkgs.writers.writePython3Bin "affinity-mcp" {
    libraries = [
      pkgs.python3Packages.anyio
      pkgs.python3Packages.jsonschema
      pkgs.python3Packages.mcp
    ];
    # Keep the source's 88-column formatting while checking other diagnostics
    flakeIgnore = [ "E501" ];
  } (pythonSource ./affinity.py);
  # Profile overrides need a transport even on a fresh install
  localCodexServers = {
    "1password".command = "/Applications/1Password.app/Contents/MacOS/1password-mcp";
    # Keep startup independent of Affinity's app-hosted SSE server
    affinity = {
      command = lib.meta.getExe affinity;
      enabled = true;
    };
  };
  primaryUser = config.system.primary.user;
  primaryHome = config.users.users.${primaryUser}.home;
  mediaAnalysisLabel = "com.apple.mediaanalysisd";
  mediaAnalysisCache = "${primaryHome}/Library/Containers/${mediaAnalysisLabel}/Data/Library/Caches";
in
{
  _class = "darwin";

  networking.hostName = "evy";
  environment.variables.FARSTEP_SKY_RUNTIME = skyRuntime;
  system.primary.user = "evy";
  users.users.evy.home = "/Users/evy";

  # Disable the Apple job without modifying the system volume or Photos library
  system.activation.steps.mediaanalysisd = {
    deps = [ "extra" ];
    text = ''
      (
        set -e
        user=${lib.strings.escapeShellArg primaryUser}
        uid=$(/usr/bin/id -u "$user")
        job="gui/$uid/${mediaAnalysisLabel}"
        /bin/launchctl disable "$job"
        if /bin/launchctl print "$job" >/dev/null 2>&1; then
          /bin/launchctl bootout "$job"
        fi
        /usr/bin/sudo -u "$user" /bin/rm -rf -- ${lib.strings.escapeShellArg mediaAnalysisCache}
      )
    '';
  };

  home = {
    file = {
      # Hjem owns the shared command files
      ".omp/agent/commands/commit.md".enable = false;
      ".omp/agent/commands/rebase.md".enable = false;
    };

    # App-materialized plugin manifests retain store paths across activations
    # Refresh both the marketplace source and installed copies after config merges
    activation.codexCuaRuntime = {
      after = [ "codexMutableSettings" ];
      before = [ ];
      data = ''
        (
          set -euo pipefail
          shopt -s nullglob
          runtime="$(${jaq} --from toml '
            .mcp_servers.node_repl |
            {
              CUA_REPL_NODE_REPL_PATH: .command,
              CODEX_CLI_PATH: .env.CODEX_CLI_PATH
            }
          ' "$HOME/.codex/config.toml")"
          for manifest in \
            "$HOME"/.codex/.tmp/bundled-marketplaces/openai-bundled/plugins/unified-computer-use/.mcp.json \
            "$HOME"/.codex/plugins/cache/openai-bundled/unified-computer-use/*/.mcp.json; do
            [[ -f "$manifest" ]] || continue
            (
              candidate="$(${lib.meta.getExe' coreutils "mktemp"} "$manifest.XXXXXX")"
              trap 'rm -f -- "$candidate"' EXIT
              ${jaq} --argjson runtime "$runtime" \
                '.mcpServers.cua_repl.env += $runtime' "$manifest" > "$candidate"
              ${lib.meta.getExe' coreutils "chmod"} --reference="$manifest" "$candidate"
              ${lib.meta.getExe' coreutils "mv"} -fT -- "$candidate" "$manifest"
            )
          done
        )
      '';
    };
  };

  programs = {
    nh.darwinFlake = "${primaryHome}/Developer/dotfiles#evy";

    codex = {
      settings.mcp_servers = localCodexServers;
      profiles = {
        review.mcp_servers = lib.attrsets.mapAttrs (_: _: { enabled = false; }) localCodexServers;
        safe.mcp_servers = lib.attrsets.mapAttrs (_: _: {
          default_tools_approval_mode = "prompt";
        }) localCodexServers;
      };
    };

    ai = {
      enable = true;
      user.enable = true;
      farstep.desktop = {
        enable = true;
        environment.FARSTEP_SKY_RUNTIME = skyRuntime;
      };
      overrides = {
        ".codex/config.toml" = lib.trivial.importJSON ../../../home/data/codex/config.json;
        ".config/opencode/opencode.json" = lib.trivial.importJSON ../../../home/data/opencode/config.json;
      };
      omp = {
        keybindings = lib.trivial.importJSON ../../../home/data/omp/keybindings.json;
        settings = lib.trivial.importJSON ../../../home/data/omp/config.json;
        # Affinity serves SSE while the desktop app is open
        mcp.mcpServers.affinity = {
          type = "sse";
          url = "http://localhost:6767/sse";
          enabled = true;
          startup = "manual";
          shutdown = "agent_end";
        };
      };
      chatgpt = {
        enable = true;
        package = null;
        patchComputerUse = true;
      };
    };
  };
}
