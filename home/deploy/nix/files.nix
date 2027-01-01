{
  pkgs,
  inputs,
  entries,
  home,
  os,
  sunbirdHome,
  includeDiscord,
  commandPath,
  configHome,
  paths,
  replace,
  substitute,
}:
let
  inherit (pkgs) lib rex;
  inherit (import ../../theme/palette { inherit inputs lib; }) palette;
  variants = { inherit (palette) light dark; };
  ansiRoles = lib.trivial.importJSON ../../theme/palette/ansi.json;
  ompDependencies =
    (lib.trivial.importJSON "${inputs.ai-source}/apps/omp/runtime/upstream/package.json").dependencies;
  normalizeFile = import ./entry.nix { inherit lib; };
  configDir = if lib.strings.hasPrefix "/" configHome then configHome else "${home}/.config";
  brewClangTidy = "/opt/homebrew/opt/llvm/bin/clang-tidy";
  arm = pkgs.stdenv.hostPlatform.isAarch64;
  packageArch = if arm then "arm64" else "x64";
  targetArch = if arm then "aarch64" else "x86_64";
  targetOS = if os == "darwin" then "apple-darwin" else "unknown-linux-musl";

  /**
    Decode a `#rrggbb` color into its red, green, and blue byte values

    # Type
    `components :: String -> [Int]`

    # Examples
    `components "#ff0080"` returns `[ 255 0 128 ]`
  */
  components =
    color: lib.lists.map lib.trivial.fromHexString (lib.strings.match "#(..)(..)(..)" color);

  /**
    Mix 85% of `colors.terminalBackground` with 15% of the foreground color,
    rounding each channel to the nearest byte

    # Type
    `surfaceMix :: { terminalBackground: String, ... } -> String -> String`

    # Examples
    `surfaceMix { terminalBackground = "#000000"; } "#ffffff"` returns `"#262626"`
  */
  surfaceMix =
    colors: color:
    let
      channels = lib.lists.zipListsWith (
        background: foreground:
        let
          byte = lib.trivial.div (85 * background + 15 * foreground + 50) 100;
        in
        lib.strings.fixedWidthString 2 "0" (lib.trivial.toHexString byte)
      ) (components colors.terminalBackground) (components color);
    in
    "#${lib.strings.toLower (lib.strings.concatStrings channels)}";

  colorMarkers = lib.attrsets.concatMapAttrs (
    variant: colors:
    lib.attrsets.concatMapAttrs (
      role: color:
      let
        label = lib.strings.toUpper "${variant}_${role}";
      in
      {
        "@COLOR_${label}@" = color;
        "@RGB_${label}@" = "rgb(${lib.strings.concatMapStringsSep ", " toString (components color)})";
      }
      // lib.attrsets.optionalAttrs (role == "success" || role == "error") {
        "@MIX_${label}@" = surfaceMix colors color;
      }
    ) colors
  ) variants;
  render = replace (
    paths
    // colorMarkers
    // {
      # Inherit the deployed extension dependency from the locked AI runtime
      "@OMP_PI_TUI_VERSION@" = ompDependencies."@oh-my-pi/pi-tui";
      "@PYTHON@" = lib.trivial.defaultTo "python3.15" (commandPath "python3.15");
      "@CLANG_TIDY@" = lib.trivial.defaultTo (
        if lib.trivial.pathExists brewClangTidy then brewClangTidy else "clang-tidy"
      ) (commandPath "clang-tidy");
      "@OMP_CLI@" = lib.meta.getExe' pkgs.aiTools.ai-tools "omp";
      "@CODEX_NATIVE_CLI@" =
        "${home}/.bun/install/global/node_modules/@openai/codex-${os}-${packageArch}/vendor/${targetArch}-${targetOS}/bin/codex";
      "@GLAMOUR_TEXT@" = "{{.text}}";
    }
  );

  /**
    Render a public source, directory, or symlink recipe relative to `home/files`
    Only `nixGenerated` templates use `sourceByOS` and `variant` (default dark)

    # Type
    `file :: AttrSet -> AttrSet`

    # Examples
    `(file { source = ".zshrc"; target = ".zshrc"; }).target` returns `".zshrc"`
  */
  file =
    entry:
    let
      template = entry.nixGenerated or false;
      source = if template then entry.sourceByOS.${os} or entry.source else entry.source;
      path = ../../files + "/${source}";
      raw = lib.trivial.readFile path;
      variant = entry.variant or "dark";
      light = variant == "light";
      # Resolve variant-specific names before expanding the resulting markers
      expandVariant = replace {
        _VARIANT_ = "_${lib.strings.toUpper variant}_";
        catppuccin_custom_variant = "catppuccin_custom_${variant}";
        "@THEME_VARIANT@" = variant;
        "@CIDER_SCROLLBAR_MIX@" = if light then "48" else "52";
        "@CIDER_SCROLLBAR_THUMB_MIX@" = if light then "44" else "50";
        "@CIDER_POWERSWOOSH_FOREGROUND@" = if light then "var(--crust)" else "var(--text)";
      };
      text = if template then render (expandVariant raw) else substitute raw;
      destination = lib.strings.trim text;
    in
    normalizeFile entry (
      if entry.symlink or false then
        {
          source =
            if template then
              lib.strings.removeSuffix "\n" text
            else if lib.strings.hasPrefix "/" destination then
              destination
            else
              "${dirOf "${home}/${entry.target}"}/${destination}";
        }
      else if !template && lib.filesystem.pathIsDirectory path then
        # Keep module siblings together when runtimes resolve symlink targets
        { source = path; }
      else
        { inherit text; }
    );

  brewTools = lib.lists.partition (tool: tool.append or false) (
    lib.lists.filter (tool: lib.lists.elem "darwin" tool.platforms) (
      lib.trivial.importJSON ../../../data/homebrew/tools.json
    )
  );
  brewFiles =
    lib.attrsets.mapAttrsToList
      (target: tools: {
        inherit target;
        text = lib.strings.concatLines (
          lib.lists.map (
            tool: ''_dotfiles_path_append_once "$HOMEBREW_PREFIX/opt/${tool.formula}/${tool.path}"''
          ) tools
        );
      })
      {
        ".config/shell/homebrew-path.sh" = brewTools.wrong;
        ".config/shell/homebrew-path-tail.sh" = brewTools.right;
      };
in
lib.lists.map file entries
++ [
  {
    target = ".local/bin/rex";
    source = lib.meta.getExe rex;
  }
]
++
  lib.lists.map
    (target: {
      inherit target;
      source = "${rex}/share/rex/skills/rex/SKILL.md";
    })
    [
      ".agents/skills/rex/SKILL.md"
      ".claude/skills/rex/SKILL.md"
    ]
++
  lib.lists.map
    (entry: {
      target = ".terminfo/${entry}";
      source = "${rex}/share/terminfo/${entry}";
    })
    [
      "x/xterm-rex"
      "78/xterm-rex"
      "r/rex"
      "72/rex"
    ]
++ lib.lists.optionals includeDiscord (
  # On Darwin and NixOS the system module installs these files
  lib.lists.concatMap
    (
      { relativeTo, files }:
      lib.attrsets.mapAttrsToList (
        target: source:
        normalizeFile {
          inherit target;
          mutable = true;
        } { inherit relativeTo source; }
      ) files
    )
    [
      {
        relativeTo = "${configDir}/Equicord/settings";
        files = pkgs.equicord-settings.entries;
      }
      {
        relativeTo = sunbirdHome;
        files = lib.attrsets.removeAttrs pkgs.sunbird-plugins.entries [ "phoenix" ];
      }
    ]
)
++ lib.lists.optionals (os == "linux") (
  lib.attrsets.mapAttrsToList (variant: colors: {
    target = ".config/kitty/${variant}-theme.auto.conf";
    text = lib.strings.concatLines (
      [
        "background ${colors.terminalBackground}"
        "foreground ${colors.terminalForeground}"
        "cursor ${colors.terminalCursor}"
        "cursor_text_color ${colors.selectionForeground}"
        "selection_background ${colors.terminalSelection}"
        "selection_foreground ${colors.selectionForeground}"
      ]
      ++ lib.lists.imap0 (index: role: "color${toString index} ${colors.${role}}") ansiRoles
    );
  }) variants
)
++ lib.lists.optionals (os == "darwin") (
  brewFiles
  ++ [
    {
      target = ".config/rex/palette.json";
      text = lib.strings.toJSON (
        variants
        // {
          ansi = ansiRoles;
        }
      );
    }
  ]
)
