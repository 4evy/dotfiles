{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs) dotfiles-permissions;
  permissionsHelper = lib.meta.getExe dotfiles-permissions;
  farstepPackage =
    config.launchd.agents.farstep-desktop.config.EnvironmentVariables.FARSTEP_PACKAGE_PATH or null;
  farstepEnv = lib.strings.optionalString (
    farstepPackage != null
  ) "DOTFILES_FARSTEP_PACKAGE=${lib.strings.escapeShellArg farstepPackage} ";
  arctisExecutable = lib.lists.head config.launchd.agents.arctis-volume-keys.config.ProgramArguments;
  keyboardExecutable = lib.lists.head config.launchd.agents.dotfiles-keyboard.config.ProgramArguments;
in
{
  environment.system.packages = [ dotfiles-permissions ];

  system.activation.steps = {
    dotfiles-permissions = {
      deps = [
        "dotfiles-applications"
        "keyboard-app"
      ];
      text = ''
        PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin \
          DOTFILES_ARCTIS_VOLUME_KEYS=${lib.strings.escapeShellArg arctisExecutable} \
          DOTFILES_KEYBOARD=${lib.strings.escapeShellArg keyboardExecutable} \
          ${farstepEnv}${permissionsHelper} --user ${lib.strings.escapeShellArg config.system.primary.user}
      '';
    };
    launchd.deps = [ "dotfiles-permissions" ];
  };
}
