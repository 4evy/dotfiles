{
  lib,
  palette,
  exceptions,
}:
let
  modernSteps = lib.lists.range 1 100;
  scales = lib.trivial.importJSON ./scales.json;

  /**
    Mark a color at a step on a Discord scale

    # Type
    `anchor :: Int -> String -> { at: Int, color: String }`

    # Examples
    `anchor 50 "#000000"` returns `{ at = 50; color = "#000000"; }`
  */
  anchor = at: color: { inherit at color; };

  /**
    Emit CSS for each named scale at the same set of steps. Anchors must
    increase strictly and cover the requested range. Between anchors, mix
    their colors in Oklab with an integer weight for the lower color

    # Type
    `scaleGroupDeclarations :: [Int] -> AttrSet [Anchor] -> String`

    # Examples
    `scaleGroupDeclarations [ 1 ] { red = [ (anchor 1 "#f00") ]; }`
    returns `"  --red-1: #f00;"`
  */
  scaleGroupDeclarations =
    steps:
    lib.strings.concatMapAttrsStringSep "\n" (
      name: anchors:
      let
        final = lib.lists.last anchors;
        pairs = lib.lists.zipLists anchors (lib.lists.tail anchors);
        checkedPairs = lib.trivial.throwIfNot (
          anchors != [ ]
          && (lib.lists.head anchors).at <= lib.lists.head steps
          && final.at >= lib.lists.last steps
          && lib.lists.all (pair: pair.fst.at < pair.snd.at) pairs
        ) "Discord color scale ${name} must have ordered anchors covering every requested step" pairs;
      in
      lib.strings.concatMapStringsSep "\n" (
        step:
        let
          pair = lib.lists.findFirst (p: step < p.snd.at) null checkedPairs;
          lower = pair.fst;
          upper = pair.snd;
          weight = lib.trivial.div ((upper.at - step) * 100) (upper.at - lower.at);
          color =
            if pair == null then
              final.color
            else if step == lower.at then
              lower.color
            else
              "color-mix(in oklab, ${lower.color} ${toString weight}%, ${upper.color})";
        in
        "  --${name}-${toString step}: ${color};"
      ) steps
    );

  /**
    Render application roles and both sets of Discord scales for a variant

    # Type
    `variantDeclarations :: String -> String`

    # Examples
    `lib.strings.hasInfix "--neutral-1:" (variantDeclarations "light")`
    returns `true`
  */
  variantDeclarations =
    variant:
    let
      colors = palette.${variant};
      roles = lib.strings.concatMapAttrsStringSep "\n" (
        role: color: "  --catppuccin-custom-${role}: ${color};"
      ) colors;

      /**
        Place a palette role at the center step between two scale endpoints

        # Type
        `accentAnchors :: Int -> Int -> Int -> String -> [Anchor]`

        # Examples
        `lib.lists.elemAt (accentAnchors 100 400 900 "blue") 1` returns
        `{ at = 400; color = colors.blue; }`
      */
      accentAnchors = first: center: last: role: [
        (anchor first (if variant == "light" then palette.light.surface else palette.dark.text))
        (anchor center colors.${role})
        (anchor last palette.dark.crust)
      ];

      neutral = lib.lists.map (
        {
          at,
          variant,
          role,
        }:
        anchor at palette.${variant}.${role}
      ) scales.neutralAnchors.${variant};
      modern = lib.attrsets.mapAttrs (_: accentAnchors 1 50 100) scales.modernAccents // {
        inherit neutral;
      };
      legacy =
        lib.attrsets.mapAttrs (_: { role, center }: accentAnchors 100 center 900 role) scales.legacyAccents
        // {
          # Stretch the neutral anchors from 1–100 to 100–900
          primary = lib.lists.map (
            { at, color }: anchor (100 + lib.trivial.div ((at - 1) * 800) 99) color
          ) neutral;
        };
    in
    ''
      ${roles}
      --catppuccin-custom-brand: var(--catppuccin-custom-accent);
      --catppuccin-custom-positive: var(--catppuccin-custom-success);
      --catppuccin-custom-positive-foreground: var(--catppuccin-custom-successForeground);
      --catppuccin-custom-critical: var(--catppuccin-custom-error);
      --catppuccin-custom-critical-foreground: var(--catppuccin-custom-errorForeground);

      /* Discord's modern neutral, branded, and status foundations. */
      ${scaleGroupDeclarations modernSteps modern}

      /* Legacy foundations still consumed by semantic and plugin tokens. */
      ${scaleGroupDeclarations scales.legacySteps legacy}
    '';
in
''
  /*
   * Catppuccin Custom for Discord
   *
   * Generated from Catppuccin Custom's application roles. Discord's native theme
   * classes map semantic tokens onto these foundations, so new components
   * inherit the palette without component-class patches.
   */

  .visual-refresh.theme-light,
  .visual-refresh .theme-light {
  ${variantDeclarations "light"}
  }

  .visual-refresh.theme-dark,
  .visual-refresh .theme-dark,
  .visual-refresh.theme-darker,
  .visual-refresh .theme-darker,
  .visual-refresh.theme-midnight,
  .visual-refresh .theme-midnight {
  ${variantDeclarations "dark"}
  }

  ${exceptions}
''
