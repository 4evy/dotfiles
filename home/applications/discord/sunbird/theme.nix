{
  inputs,
  lib,
  writeText,
}:
let
  inherit (import ../../../theme/palette { inherit inputs lib; }) palette;
  # Sunbird expands these aliases into Phoenix's native semantic colors
  css = lib.strings.concatMapAttrsStringSep "\n" (mode: colors: ''
    .theme-${mode} {
      --bg-tertiary: ${colors.crust};
      --bg-secondary: ${colors.sidebar};
      --bg-primary: ${colors.canvas};
      --bg-elevated: ${colors.surfaceRaised};
      --accent-color: ${colors.accent};
      --ui-border-color: ${colors.border};
      --text-normal: ${colors.text};
      --text-muted: ${colors.textMuted};
      --text-link: ${colors.infoForeground};
      --text-feedback-positive: ${colors.successForeground};
      --text-feedback-critical: ${colors.errorForeground};
      --text-feedback-warning: ${colors.warningForeground};
    }
  '') palette;
in
writeText "catppuccin-custom.js" ''
  // @description Catppuccin Custom colors for Discord Phoenix
  // @platform desktop
  if (phoenix.themes?.supported()) {
    phoenix.themes.setCss(${lib.strings.toJSON css});
  }
''
