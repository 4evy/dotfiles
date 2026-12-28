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
in
{
  environment.system.packages = [ dotfiles-permissions ];

  system.activation.steps = {
    dotfiles-permissions = {
      deps = [
        "dotfiles-applications"
        "keyboard-app"
        "input-agents"
      ];
      text = ''
        PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin \
          ${farstepEnv}${permissionsHelper} --user ${lib.strings.escapeShellArg config.system.primary.user}
      '';
    };
    launchd.deps = [ "dotfiles-permissions" ];
  };
}
