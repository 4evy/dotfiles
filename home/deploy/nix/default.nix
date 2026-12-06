{
  pkgs,
  inputs,
  packages,
  environment,
}:
let
  inherit (pkgs)
    helium-browser
    helium-configured
    lib
    linkFarm
    writeText
    ;
  home = environment.HOME or "";
  inherit (import ../../../data/nix/applications.nix) fedora;

  /**
    Resolve an XDG directory, falling back to a path relative to `HOME`

    # Type
    `xdg :: String -> String -> String`

    # Examples
    With `HOME = "/home/user"` and no `XDG_CONFIG_HOME`,
    `xdg "XDG_CONFIG_HOME" ".config"` returns `"/home/user/.config"`
  */
  xdg =
    name: fallback:
    let
      value = environment.${name} or "";
    in
    if value == "" then "${home}/${fallback}" else value;
  configHome = xdg "XDG_CONFIG_HOME" ".config";
  dataHome = xdg "XDG_DATA_HOME" ".local/share";
  stateHome = xdg "XDG_STATE_HOME" ".local/state";
  profile = "${stateHome}/hjem/standalone/current-profile";
  heliumAppDir =
    (linkFarm "helium-browser-app" {
      "helium-wrapper" = lib.meta.getExe helium-browser;
      # Tweezle matches desktop_exec against the configured launcher name
      "helium.desktop" = "${helium-configured}/share/applications/helium.desktop";
      "product_logo_256.png" = "${helium-browser}/share/icons/hicolor/256x256/apps/helium.png";
    }).overrideAttrs
      {
        passthru = { inherit (helium-browser) updateScript; };
      };
  environmentFile = writeText "hjem-environment.conf" ''
    PATH=${profile}/bin:''${PATH}
    MANPATH=${profile}/share/man:''${MANPATH}
    INFOPATH=${profile}/share/info:''${INFOPATH}
    XDG_DATA_DIRS=${profile}/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}
  '';
  # Runtime home and state directories may contain XML metacharacters
  fonts = writeText "hjem-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <dir>${lib.strings.escapeXML "${profile}/share/fonts"}</dir>
    </fontconfig>
  '';
in
assert lib.asserts.assertMsg (
  home != "" && lib.strings.hasPrefix "/" home
) "Hjem requires an absolute HOME in its runtime environment";
{
  packages = lib.lists.map toString packages;
  # Share public file validation and serialization with the main home manifest
  manifest = import ./manifest.nix {
    inherit pkgs inputs home;
    # Match the standalone manifest's existing non-clobbering policy
    clobberDefault = false;
    files = [
      {
        source = fonts;
        relativeTo = configHome;
        target = "fontconfig/conf.d/10-hjem-fonts.conf";
      }
      {
        source = environmentFile;
        relativeTo = configHome;
        target = "environment.d/50-hjem.conf";
      }
    ]
    ++ lib.lists.optional fedora.helium {
      source = heliumAppDir;
      relativeTo = dataHome;
      target = "hjem/helium";
    };
  };
}
