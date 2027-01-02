{ lib }:
/**
  Strip a Python script's Nix or uv launcher so the Nixpkgs Python writer can
  supply its own interpreter before running Flake8

  # Inputs
  `path`: Python source starting with a Nix shell or uv script shebang

  # Type
  `pythonSource :: Path -> String`

  # Examples
  `pythonSource ./hello.py` returns `"print('hello')\n"` for a script whose
  launcher is followed by `print('hello')`
*/
path:
let
  source = lib.trivial.readFile path;
  body = builtins.match "(#!/usr/bin/env nix\n#! nix shell [^\n]*|#!/usr/bin/env -S uv run --no-project --script)\n(.*)" source;
in
assert body != null;
lib.lists.last body
