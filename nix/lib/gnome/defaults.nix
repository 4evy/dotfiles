{ lib }:
let
  inherit (lib.gvariant) mkEmptyArray type;
  staticSettings = lib.trivial.importTOML ./defaults.toml;
  emptyKeybinding = mkEmptyArray type.string;
  # GVariant cannot infer the element type of a disabled shortcut
  wmKeybindings = lib.attrsets.mapAttrs (
    _: keys: if keys == [ ] then emptyKeybinding else keys
  ) staticSettings."org/gnome/desktop/wm/keybindings";
  workspaceNumbers = lib.lists.map toString (lib.lists.range 1 9);

  /**
    Generate GNOME workspace shortcuts for a binding prefix and modifier string

    # Type
    `workspaceBindings :: String -> String -> AttrSet [String]`

    # Examples
    `(workspaceBindings "move-to-workspace" "<Shift>").move-to-workspace-1`
    returns `[ "<Super><Shift>1" ]`
  */
  workspaceBindings =
    prefix: modifiers:
    lib.attrsets.genAttrs' workspaceNumbers (
      number: lib.attrsets.nameValuePair "${prefix}-${number}" [ "<Super>${modifiers}${number}" ]
    );
  bindings = lib.trivial.importJSON ../../../tools/tiling/bindings.json;
in
staticSettings
// {
  "org/gnome/desktop/wm/keybindings" =
    wmKeybindings
    // workspaceBindings "switch-to-workspace" ""
    // workspaceBindings "move-to-workspace" "<Shift>";
  # Workspace shortcuts must not also activate GNOME's application shortcuts
  "org/gnome/shell/keybindings" = lib.attrsets.genAttrs' workspaceNumbers (
    number: lib.attrsets.nameValuePair "switch-to-application-${number}" emptyKeybinding
  );
  "org/gnome/shell/extensions/hyper-window-tiling" = lib.attrsets.mapAttrs (_: binding: [
    binding.gnome.accelerator
  ]) bindings;
}
