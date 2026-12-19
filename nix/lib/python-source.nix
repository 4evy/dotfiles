{ lib }:
/**
  Read a Python script without its two-line Nix launcher. The Nixpkgs Python
  writer supplies its own interpreter before running Flake8

  # Inputs
  `path`: Python source starting with a Nix shell shebang

  # Type
  `pythonSource :: Path -> String`

  # Examples
  `pythonSource ./hello.py` returns `"print('hello')\n"` for a script whose
  launcher is followed by `print('hello')`
*/
path:
let
  source = lib.trivial.readFile path;
  body = builtins.match "#!/usr/bin/env nix\n#! nix shell [^\n]*\n(.*)" source;
in
assert body != null;
lib.lists.head body
