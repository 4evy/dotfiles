{
  callPackage,
  dotfilesSourcePins,
  lib,
  symlinkJoin,
  unstable,
}:
let
  sourcePin = dotfilesSourcePins.toshy;
  source = sourcePin.outPath;
  version = lib.strings.removePrefix "Toshy_v" sourcePin.version;
  # Toshy supplies its own packageOverrides, so extend the package set first
  # without changing any of the other Python runtimes
  python =
    (unstable.extend (
      _: prev: {
        pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
          (_: pyPrev: {
            # Serialize X11 request/reply pairs so concurrent calls cannot steal replies
            i3ipc = pyPrev.i3ipc.overridePythonAttrs (old: {
              patches = (old.patches or [ ]) ++ [ ./i3ipc/i3ipc.patch ];
              passthru = (old.passthru or { }) // {
                inherit (sourcePin) updateScript;
              };
            });
          })
        ];
      }
    )).python314;
  # Use Python 3.14 while upstream dependencies catch up with Python 3.15
  upstreamRuntime =
    (callPackage "${source}/nix/toshy-runtime.nix" {
      toshySrc = source;
      python3 = python;
    }).overrideAttrs
      (old: {
        doCheck = false;
        doInstallCheck = false;
        passthru = (old.passthru or { }) // {
          inherit (sourcePin) updateScript;
        };
      });
in
symlinkJoin {
  name = "toshy-runtime-${version}";
  paths = [ upstreamRuntime ];
  postBuild = ''
    mkdir -p $out/share/toshy
    echo '${sourcePin.revision}' > $out/share/toshy/revision
    echo '${sourcePin.version}' > $out/share/toshy/version
    ln -s ${source} $out/share/toshy/source
  '';
  passthru = (upstreamRuntime.passthru or { }) // {
    inherit source;
    inherit (sourcePin) revision updateScript version;
  };
  inherit (upstreamRuntime) meta;
}
