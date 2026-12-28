{
  inputs,
  lib,
  os,
}:
let
  /**
    Map every leaf under `source` into a home-relative `target` directory

    Symlink leaves are preserved and empty directories are omitted

    # Type
    `files :: Path -> String -> [{ source: Path, target: String }]`

    # Examples
    If `./plugin` contains only `init.zsh`, `files ./plugin ".plugin"` returns
    `[ { source = ./plugin/init.zsh; target = ".plugin/init.zsh"; } ]`
  */
  files =
    source: target:
    lib.lists.map (path: {
      source = path;
      target = "${target}/${lib.strings.removePrefix "${toString source}/" (toString path)}";
    }) (lib.filesystem.listFilesRecursive source);
in
files inputs.source-oh-my-zsh ".oh-my-zsh"
++ files inputs.source-zsh-autosuggestions ".oh-my-zsh/custom/plugins/zsh-autosuggestions"
++ files inputs.source-zsh-syntax-highlighting ".oh-my-zsh/custom/plugins/zsh-syntax-highlighting"
++ files inputs.source-fzf-tab ".oh-my-zsh/custom/plugins/fzf-tab"
++ files inputs.source-oh-my-bash ".oh-my-bash"
++ files inputs.source-fzf-tab-completion ".fzf-tab-completion"
++ lib.lists.optional (os == "darwin") {
  source = inputs.source-noto-color-emoji;
  target = ".local/share/fonts/NotoColorEmoji/NotoColorEmoji.ttf";
}
