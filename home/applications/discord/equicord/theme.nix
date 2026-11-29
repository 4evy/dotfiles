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
  neutralAnchors = lib.attrsets.mapAttrs (
    _:
    lib.lists.map (
      {
        at,
        variant,
        role,
      }:
      anchor at palette.${variant}.${role}
    )
  ) scales.neutralAnchors;

  /**
    Pair consecutive anchors in a nonempty ordered list

    # Type
    `adjacentAnchorPairs :: [Anchor] -> [{ lower: Anchor, upper: Anchor }]`

    # Examples
    `adjacentAnchorPairs [ a b c ]` returns
    `[ { lower = a; upper = b; } { lower = b; upper = c; } ]`
  */
  adjacentAnchorPairs =
    anchors:
    lib.lists.zipListsWith (lower: upper: { inherit lower upper; }) anchors (lib.lists.tail anchors);

  /**
    Return ordered anchors that cover all requested steps, or throw for `name`

    # Type
    `validateAnchors :: String -> [Int] -> [Anchor] -> [Anchor]`

    # Examples
    With `a.at = 1` and `b.at = 10`, `validateAnchors "red" [ 5 ] [ a b ]`
    returns `[ a b ]`
  */
  validateAnchors =
    name: steps: anchors:
    lib.trivial.throwIfNot (
      anchors != [ ]
      && (lib.lists.head anchors).at <= lib.lists.head steps
      && (lib.lists.last anchors).at >= lib.lists.last steps
      && lib.lists.all ({ lower, upper }: lower.at < upper.at) (adjacentAnchorPairs anchors)
    ) "Discord color scale ${name} must have ordered anchors covering every requested step" anchors;

  /**
    Select the interpolation interval for a step, clamping at the final anchor

    # Type
    `anchorPairAt :: [Anchor] -> Int -> { lower: Anchor, upper: Anchor }`

    # Examples
    If `b.at = 10`, `anchorPairAt [ a b ] 10` returns `{ lower = b; upper = b; }`
  */
  anchorPairAt =
    anchors: step:
    let
      final = lib.lists.last anchors;
    in
    lib.lists.findFirst ({ upper, ... }: step < upper.at) {
      lower = final;
      upper = final;
    } (adjacentAnchorPairs anchors);

  /**
    Return an exact anchor color or a CSS interpolation for the requested step

    # Type
    `colorAt :: [Anchor] -> Int -> String`

    # Examples
    `colorAt [ (anchor 1 "#ffffff") (anchor 3 "#000000") ] 2` returns
    `"color-mix(in oklab, #ffffff 50%, #000000)"`
  */
  colorAt =
    anchors: step:
    let
      inherit (anchorPairAt anchors step) lower upper;
      lowerWeight =
        if lower.at == upper.at then
          100
        else
          lib.trivial.div ((upper.at - step) * 100) (upper.at - lower.at);
    in
    if step == lower.at || lower.at == upper.at then
      lower.color
    else
      "color-mix(in oklab, ${lower.color} ${toString lowerWeight}%, ${upper.color})";

  /**
    Emit custom CSS properties for named steps covered by the given anchors

    # Type
    `scaleDeclarations :: String -> [Int] -> [Anchor] -> String`

    # Examples
    `scaleDeclarations "red" [ 1 ] [ (anchor 1 "#f00") ]` returns
    `"  --red-1: #f00;"`
  */
  scaleDeclarations =
    name: steps: anchors:
    let
      checkedAnchors = validateAnchors name steps anchors;
    in
    lib.strings.concatMapStringsSep "\n" (
      step: "  --${name}-${toString step}: ${colorAt checkedAnchors step};"
    ) steps;

  /**
    Emit CSS for each named scale at the same set of steps

    # Type
    `scaleGroupDeclarations :: [Int] -> AttrSet [Anchor] -> String`

    # Examples
    `scaleGroupDeclarations [ 1 ] { red = [ (anchor 1 "#f00") ]; }`
    returns `"  --red-1: #f00;"`
  */
  scaleGroupDeclarations =
    steps: scales: lib.strings.concatMapAttrsStringSep "\n" (name: scaleDeclarations name steps) scales;

  /**
    Emit a CSS custom property for each named application color

    # Type
    `paletteDeclarations :: AttrSet String -> String`

    # Examples
    `paletteDeclarations { accent = "#fac"; }` returns
    `"  --catppuccin-custom-accent: #fac;"`
  */
  paletteDeclarations =
    colors:
    lib.strings.concatMapAttrsStringSep "\n" (
      role: color: "  --catppuccin-custom-${role}: ${color};"
    ) colors;

  /**
    Place a palette role halfway along Discord's modern scale for `variant`

    # Type
    `accentAnchors :: String -> String -> [Anchor]`

    # Examples
    `lib.lists.elemAt (accentAnchors "dark" "blue") 1` returns
    `{ at = 50; color = palette.dark.blue; }`
  */
  accentAnchors = variant: role: [
    (anchor 1 (if variant == "light" then palette.light.surface else palette.dark.text))
    (anchor 50 palette.${variant}.${role})
    (anchor 100 palette.dark.crust)
  ];

  /**
    Place a palette role at `center` on a legacy scale for `variant`

    # Type
    `legacyAccentAnchors :: String -> String -> Int -> [Anchor]`

    # Examples
    `lib.lists.elemAt (legacyAccentAnchors "dark" "blue" 400) 1` returns
    `{ at = 400; color = palette.dark.blue; }`
  */
  legacyAccentAnchors = variant: role: center: [
    (anchor 100 (if variant == "light" then palette.light.surface else palette.dark.text))
    (anchor center palette.${variant}.${role})
    (anchor 900 palette.dark.crust)
  ];

  /**
    Stretch one variant's neutral anchors from the modern to the legacy range

    # Type
    `legacyNeutralAnchors :: String -> [Anchor]`

    # Examples
    `(lib.lists.head (legacyNeutralAnchors "light")).at` returns `100`
  */
  legacyNeutralAnchors =
    variant:
    lib.lists.map (
      { at, color }:
      anchor (100 + lib.trivial.div ((at - 1) * 800) 99) color
    ) neutralAnchors.${variant};

  /**
    Collect Discord's modern color scales for one palette variant

    # Type
    `modernScales :: String -> AttrSet [Anchor]`

    # Examples
    `(modernScales "light").neutral` returns `neutralAnchors.light`
  */
  modernScales =
    variant:
    lib.attrsets.mapAttrs (_: accentAnchors variant) scales.modernAccents
    // {
      neutral = neutralAnchors.${variant};
    };

  /**
    Collect the legacy scales that still feed Discord's semantic tokens

    # Type
    `legacyScales :: String -> AttrSet [Anchor]`

    # Examples
    `(legacyScales "dark").primary` returns `legacyNeutralAnchors "dark"`
  */
  legacyScales =
    variant:
    lib.attrsets.mapAttrs (
      _: { role, center }: legacyAccentAnchors variant role center
    ) scales.legacyAccents
    // {
      primary = legacyNeutralAnchors variant;
    };

  /**
    Render application roles and both sets of Discord scales for a variant

    # Type
    `variantDeclarations :: String -> String`

    # Examples
    `lib.strings.hasInfix "--neutral-1:" (variantDeclarations "light")`
    returns `true`
  */
  variantDeclarations = variant: ''
    ${paletteDeclarations palette.${variant}}
    --catppuccin-custom-brand: var(--catppuccin-custom-accent);
    --catppuccin-custom-positive: var(--catppuccin-custom-success);
    --catppuccin-custom-positive-foreground: var(--catppuccin-custom-successForeground);
    --catppuccin-custom-critical: var(--catppuccin-custom-error);
    --catppuccin-custom-critical-foreground: var(--catppuccin-custom-errorForeground);

    /* Discord's modern neutral, branded, and status foundations. */
    ${scaleGroupDeclarations modernSteps (modernScales variant)}

    /* Legacy foundations still consumed by semantic and plugin tokens. */
    ${scaleGroupDeclarations scales.legacySteps (legacyScales variant)}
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
