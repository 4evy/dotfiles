{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs) dotfiles-permissions;
  directory = "/Library/Application Support/dev.4evy.input";
  driver = pkgs.callPackage ./arctis-driver.nix { source = inputs.source-proxy-audio-device; };
in
{
  system.build.arctisDriver = driver;
  system.activation.steps.input-agents.text = ''
    # Store optimisation creates hard links in /nix/store/.links. TCC can
    # resolve that alias instead of the granted path on a later check
    /usr/bin/install -d -o root -g wheel -m 755 ${lib.strings.escapeShellArg directory}
    /usr/bin/install -C -o root -g wheel -m 755 \
      ${lib.meta.getExe' dotfiles-permissions "dotfiles-keyboard"} ${lib.strings.escapeShellArg directory}

    (
      stage=$(/usr/bin/mktemp -d)
      trap '/bin/rm -rf "$stage"' EXIT
      /bin/cp -R ${driver}/ArctisAudio.driver "$stage/"
      /bin/chmod -R u+w "$stage/ArctisAudio.driver"
      /usr/bin/codesign --force --sign - "$stage/ArctisAudio.driver"
      /usr/bin/codesign --verify --strict "$stage/ArctisAudio.driver"
      changes=$(${lib.meta.getExe pkgs.rsync} --recursive --checksum --perms --itemize-changes \
        "$stage/ArctisAudio.driver/" /Library/Audio/Plug-Ins/HAL/ArctisAudio.driver/)
      if [ -n "$changes" ]; then
        /usr/bin/killall -TERM coreaudiod || true
      fi
    )
  '';

  launchd.agents = {
    dotfiles-keyboard = {
      enable = true;
      restart.triggers = [ dotfiles-permissions ];
      config = {
        Label = "dev.4evy.dotfiles-keyboard";
        ProgramArguments = [ "${directory}/dotfiles-keyboard" ];
        KeepAlive = true;
        ProcessType = "Interactive";
      };
    };
    arctis-volume-keys = {
      enable = true;
      config = {
        Label = "dev.4evy.arctis-volume-keys";
        ProgramArguments = [ (lib.meta.getExe' dotfiles-permissions "arctis-volume-keys") ];
        KeepAlive = true;
        ProcessType = "Interactive";
      };
    };
  };
}
