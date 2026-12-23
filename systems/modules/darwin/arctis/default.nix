{
  lib,
  pkgs,
  ...
}:
let
  executable = lib.meta.getExe' pkgs.dotfiles-permissions "arctis-volume-keys";
in
{
  launchd.agents.arctis-volume-keys.config = {
    Label = "dev.4evy.arctis-volume-keys";
    ProgramArguments = [ executable ];
    RunAtLoad = true;
    KeepAlive = {
      SuccessfulExit = false;
    };
  };
}
