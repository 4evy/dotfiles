{
  config,
  lib,
  pkgs,
  ...
}:
{
  systemd.tmpfiles.settings.zed-remote =
    let
      inherit (config.local.user) group home name;
      inherit (pkgs.zed-editor) remote_server remoteServerExecutableName;
    in
    {
      "${home}/.zed_server".d = {
        mode = "0755";
        user = name;
        inherit group;
      };
      "${home}/.zed_server/${remoteServerExecutableName}"."L+".argument =
        lib.meta.getExe' remote_server remoteServerExecutableName;
    };
}
