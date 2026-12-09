{
  # Apply the Fedora package and home-file selections with `just hjem::switch`
  fedora = {
    chatgpt = true;
    discord = true; # Discord with Equicord and Krisp, plus Phoenix with Sunbird
    helium = true;
    zed = true;
  };

  # null builds all supported Mitos grammars; [] builds none
  # For example: [ "bash" "nix" "rust" "typescript" ]
  mitosGrammars = null;
}
