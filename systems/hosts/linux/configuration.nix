{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.local.user) group home name;
  inherit (lib.attrsets) attrValues;
  inherit (lib.trivial) importTOML;
  inherit (pkgs)
    linkFarm
    linuxPackages_latest
    nerd-fonts
    unstable
    ;
  inherit (unstable) tailscale;

  dotfilesFontconfig = linkFarm "dotfiles-fontconfig" {
    "etc/fonts/conf.d/45-interface-fonts.conf" =
      ../../../home/files/.config/fontconfig/conf.d/45-interface-fonts.conf;
    "etc/fonts/conf.d/50-code-monospace.conf" =
      ../../../home/files/.config/fontconfig/conf.d/50-code-monospace.conf;
  };
  locale = "en_US.UTF-8";

in
{
  _class = "nixos";

  imports = [
    ./hardware-configuration.nix
  ];

  boot = {
    kernelPackages = linuxPackages_latest;
    loader = {
      efi.canTouchEfiVariables = true;
      systemd-boot = {
        enable = true;
        bootCounting.enable = true;
        configurationLimit = 10;
        editor = false;
      };
    };
  };

  environment = {
    systemPackages = attrValues {
      inherit (pkgs)
        firefox
        libreoffice
        prismlauncher
        rsync
        rustdesk-flutter
        ;
      inherit (unstable) jq;
    };

    etc."xdg/autostart/1password.desktop".source =
      ../../../home/files/.config/autostart/1password.desktop;
  };

  fonts = {
    fontconfig = {
      confPackages = attrValues { inherit dotfilesFontconfig; };
      defaultFonts = {
        sansSerif = [
          "Noto Sans"
          "Noto Sans CJK JP"
          "Noto Color Emoji"
        ];
        serif = [
          "Noto Serif"
          "Noto Serif CJK JP"
          "Noto Color Emoji"
        ];
        monospace = [
          "JetBrainsMono Nerd Font Mono"
          "Noto Sans Mono"
          "Symbols Nerd Font Mono"
          "Noto Color Emoji"
        ];
        emoji = [ "Noto Color Emoji" ];
      };
    };
    packages = attrValues {
      inherit (pkgs)
        noto-fonts
        noto-fonts-cjk-sans
        noto-fonts-cjk-serif
        noto-fonts-color-emoji
        ;
      inherit (nerd-fonts) symbols-only;
    };
  };

  hardware = {
    bluetooth = {
      enable = true;
      powerOnBoot = true;
    };

    nvidia.prime = {
      reverseSync.enable = true;
      offload.enableOffloadCmd = true;
      amdgpuBusId = "PCI:5:0:0";
      nvidiaBusId = "PCI:1:0:0";
    };
  };

  i18n = {
    defaultLocale = locale;
    extraLocaleSettings = lib.attrsets.genAttrs [
      "LC_ADDRESS"
      "LC_IDENTIFICATION"
      "LC_MEASUREMENT"
      "LC_MONETARY"
      "LC_NAME"
      "LC_NUMERIC"
      "LC_PAPER"
      "LC_TELEPHONE"
      "LC_TIME"
    ] (_: locale);
  };

  local = {
    user.name = "evy";
    shell.enable = true;
    gnome.enable = true;
    dconf.enable = true;
    nvidia.enable = true;
    amd.hip.enable = true;
    # Retain ad hoc builds and editor tools without entering a project shell
    development.systemSDKs = [
      "go"
      "jvm"
      "native"
      "rust"
    ];
    toshy.enable = true;
    nix.githubTokenFile = config.sops.secrets.github-token.path;
  };

  networking = {
    hostName = "nixos";
    networkmanager.ensureProfiles = {
      environmentFiles = [ config.sops.secrets.networkmanager-environment.path ];
      profiles = lib.modules.mkDefinition {
        file = toString ./networkmanager.toml;
        value = importTOML ./networkmanager.toml;
      };
    };
  };

  programs = {
    _1password.enable = true;
    _1password-gui = {
      enable = true;
      polkitPolicyOwners = [ name ];
    };
  };

  security.rtkit.enable = true;

  services = {
    xserver.enable = true;
    tailscale.enable = true;
    tailscale.package = tailscale;

    atuin = {
      enable = true;
      port = 8888;
      openFirewall = false;
      openRegistration = false;
      host = "127.0.0.1";
      maxHistoryLength = 8192;
      database.createLocally = true;
    };

    pipewire = {
      enable = true;
      audio.enable = true;
      alsa = {
        enable = true;
        support32Bit = true;
      };
      pulse.enable = true;
      wireplumber.extraConfig = {
        # Fixes the "Corsair HS80 Wireless" Volume desync between Headset & System
        "volume-sync" = {
          "bluez5.enable-hw-volume" = false;
        };
      };
    };
  };

  sops = {
    age.keyFile = "${home}/.config/sops/age/keys.txt";
    defaultSopsFile = ../../../secrets/secrets.yaml;
    validateSopsFiles = false;
    secrets = {
      github-token = {
        mode = "0440";
        inherit group;
      };
      networkmanager-environment = { };
      user-password-hash.neededForUsers = true;
    };
  };

  system.stateVersion = "25.11";

  systemd.tmpfiles.settings.dotfiles = {
    "${home}/.local/bin".d = {
      mode = "0755";
      user = name;
      inherit group;
    };
  };

  time.timeZone = "Europe/Sofia";

  users = {
    mutableUsers = false;
    groups = {
      ${name} = { };
      keys.members = [ name ];
    };
    users = {
      ${name} = {
        isNormalUser = true;
        # Match the shared desktop protection drop-in for user-1000.slice
        uid = 1000;
        group = name;
        extraGroups = [
          "wheel"
          "network"
          "networkmanager"
          "audio"
          "keys"
        ];
        hashedPasswordFile = config.sops.secrets."user-password-hash".path;
        openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAc3DwiG6OJVICR7FQQE+I9R2447GFLrIRyF9+xP6aM5"
        ];
      };
    };
  };
}
