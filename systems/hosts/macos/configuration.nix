{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs) coreutils;
  inherit (inputs.self.lib.ghidraIntegration pkgs.stdenv.hostPlatform.system)
    aiHost
    aiOverrides
    ;

  jaq = lib.meta.getExe pkgs.jaq;
  affinity = pkgs.writers.writePython3Bin "affinity-mcp" {
    libraries = [ pkgs.python3Packages.mcp_1 ];
    # Keep the source's 88-column formatting while checking other diagnostics
    flakeIgnore = [ "E501" ];
  } ./affinity.py;
  primaryUser = config.system.primary.user;
  primaryHome = config.users.users.${primaryUser}.home;
  /**
    Render a user activation step for a mutable client settings file.
    Remove only the retired suite's command; preserve custom Ghidra servers

    # Type
    `retireBridge :: String -> String -> String -> String`

    # Examples
    `retireBridge "json" "mcpServers" ".omp/agent/mcp.json"` returns the shell
    fragment that checks the OMP registry before merging it
  */
  retireBridge =
    format: table: file:
    let
      path = "${primaryHome}/${file}";
      suffix = "/bin/ghidra-ai-mcp-ghidra";
      merger = inputs.ai.inputs.home-manager.lib.hm.generators.mkImpureConfigMerger {
        inherit pkgs format path;
        empty = "{}";
        staticSettings = (pkgs.formats.${format} { }).generate "retired-bridge.${format}" {
          inherit suffix;
        };
        jqOperation = ''
          $dynamic | if (.${table}.ghidra.command // "" |
            type == "string" and startswith("${builtins.storeDir}/") and endswith($static.suffix))
          then del(.${table}.ghidra) else . end
        '';
      };
    in
    ''
      if [[ -f ${lib.strings.escapeShellArg path} ]] && /usr/bin/grep -Fq ${lib.strings.escapeShellArg suffix} ${lib.strings.escapeShellArg path}; then
        ${merger}
      fi
    '';
  mediaAnalysisLabel = "com.apple.mediaanalysisd";
  mediaAnalysisCache = "${primaryHome}/Library/Containers/${mediaAnalysisLabel}/Data/Library/Caches";
in
{
  _class = "darwin";

  networking.hostName = "evy";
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
      # Preserve the locally maintained review profile
      ".codex/review.config.toml".enable = false;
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

    activation.retireGhidraBridge = lib.modules.mkIf (!(aiHost ? ghidraBridge)) {
      after = [
        "codexMutableSettings"
        "ompSettings"
      ];
      before = [ ];
      data =
        retireBridge "toml" "mcp_servers" ".codex/config.toml"
        + retireBridge "json" "mcpServers" ".omp/agent/mcp.json";
    };
  };

  programs = {
    # Keep startup independent of Affinity's app-hosted SSE server
    codex.settings.mcp_servers.affinity = {
      command = lib.meta.getExe affinity;
      enabled = true;
    };

    mcp = {
      enable = true;
      # The AI renderer configures OMP; the shared registry also feeds Claude
      servers = lib.attrsets.optionalAttrs (aiHost ? ghidraBridge) {
        ghidra.command = aiHost.ghidraBridge;
      };
    };

    ai = {
      enable = true;
      host = aiHost;
      user.enable = true;
      farstep.desktop.enable = true;
      overrides = lib.attrsets.recursiveUpdate aiOverrides {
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
