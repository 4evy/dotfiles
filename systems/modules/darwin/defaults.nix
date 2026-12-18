_:
let
  # Finder replaces this dictionary, so retain usable icon and label geometry
  iconViewSettings = {
    arrangeBy = "name";
    backgroundType = 0;
    backgroundColorRed = 1.0;
    backgroundColorGreen = 1.0;
    backgroundColorBlue = 1.0;
    gridOffsetX = 0.0;
    gridOffsetY = 0.0;
    gridSpacing = 54.0;
    iconSize = 64.0;
    labelOnBottom = true;
    showIconPreview = true;
    showItemInfo = false;
    textSize = 12.0;
    viewOptionsVersion = 1;
  };
in
{
  system.defaults = {
    LaunchServices = {
      LSQuarantine = false;
    };
    SoftwareUpdate = {
      AutomaticallyInstallMacOSUpdates = false;
    };
    NSGlobalDomain = {
      KeyRepeat = 2;
      AppleMetricUnits = 1;
      AppleInterfaceStyleSwitchesAutomatically = true;
      NSAutomaticWindowAnimationsEnabled = false;
      NSDocumentSaveNewDocumentsToCloud = false;
      NSAutomaticCapitalizationEnabled = false;
      NSAutomaticSpellingCorrectionEnabled = false;
      NSAutomaticPeriodSubstitutionEnabled = false;
      NSAutomaticDashSubstitutionEnabled = false;
      NSAutomaticQuoteSubstitutionEnabled = false;
    };
    menuExtraClock = {
      Show24Hour = true;
      ShowSeconds = true;
      ShowDate = 2;
    };
    finder = {
      AppleShowAllFiles = false;
      AppleShowAllExtensions = true;
      FXEnableExtensionChangeWarning = false;
      FXPreferredViewStyle = "icnv";
      QuitMenuItem = true;
      ShowPathbar = true;
    };
    # The SteelSeries Arctis Nova Pro Wireless base station provides both mic
    # input and headphone output over USB. By default, macOS groups those streams
    # into one Core Audio device. Turning the headset wheel or the base dial can
    # leave playback crackling even after the volume has stopped changing
    #
    # During the crackle, the USB audio driver receives empty mic transfers and
    # reports increasing clock drift. That points to input timing affecting
    # playback on the combined device; why a knob turn triggers it is unclear
    #
    # Setting audioDevices to "multiple" makes the driver expose the Arctis mic
    # and headphones as separate Core Audio devices. This works around the
    # crackle without changing the sample rate or restarting audio after each
    # volume adjustment. It changes stream grouping for all USB audio devices,
    # not just the Arctis, and does not enable keyboard volume control
    CustomSystemPreferences."/Library/Preferences/com.apple.usbaudiod.defaults".audioDevices =
      "multiple";
    CustomUserPreferences = {
      "com.apple.finder" = {
        # Keep new icons packed by name instead of preserving free-form positions
        # Existing per-folder .DS_Store overrides need a one-time migration too
        StandardViewSettings.IconViewSettings = iconViewSettings;
        FK_StandardViewSettings.IconViewSettings = iconViewSettings;
        DesktopViewSettings.IconViewSettings = iconViewSettings;
      };
      # Raycast's updater replaces the root-owned bundle that ndw manages
      "com.raycast.macos".DisableAutomaticUpdates = true;
      "com.superlogical.rex" = {
        RexAppUpdateChannel = "snapshot";
        "Workspace.appIcon" = "spook";
        "Workspace.appIconVisibility" = "dockOnly";
        # Rex stores Glass under its legacy blendTheme value
        "Workspace.interfaceStyle" = "blendTheme";
        "Workspace.paneDensity" = "compact";
        "Workspace.tabBarEdge" = "bottom";
        "Workspace.tabStyle" = "horizontal";
        "Workspace.usesPaneGlass" = true;
        "rex.agents.names-sessions" = true;
      };
    };
    dock = {
      autohide = true;
      magnification = false;
      orientation = "bottom";
      show-recents = false;
      showhidden = true;
      tilesize = 65;
      wvous-tl-corner = 1;
      wvous-tr-corner = 1;
      wvous-bl-corner = 1;
      wvous-br-corner = 1;
    };
  };
}
