{
  # Apply the Fedora package and home-file selections with `just hjem::switch`
  fedora = {
    chatgpt = true;
    discord = true; # The configured Discord client includes Equicord and Krisp
    helium = true;
    zed = true;
  };

  # Install the analysis suite and expose its bridge to the AI clients together
  # Apply with `just setup::darwin`
  darwin.ghidra = true;
}
