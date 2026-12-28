{
  lib,
  canExecute,
  isDarwin,
  tic,
  bundle,
}:
''
  mkdir rex-data
  (
    cd rex-data
    db="$terminfo/share/terminfo"
    tar -xzf ${bundle} rex/50-rex.conf ${lib.strings.optionalString (!canExecute) "rex/xterm-rex.bin"}
    install -Dm644 rex/50-rex.conf "$sshConfig/share/rex/ssh_config.d/50-rex.conf"

    ${
      if canExecute then
        ''
          set -o pipefail
          mkdir -p "$db"
          "$out/bin/rex" terminfo show | ${tic} -x -o "$db" -
        ''
      else
        ''
          # Cross builds cannot run the target CLI; use its pinned release entry
          install -Dm644 rex/xterm-rex.bin "$db/x/xterm-rex"
          mkdir "$db/r"
          ln -s ../x/xterm-rex "$db/r/rex"
        ''
    }

    # Hjem exposes both layouts; Apple's ncurses only reads hex paths
    cd "$db"
    if [[ ! -d x ]]; then
      ln -s 78 x
      ln -s 72 r
    elif ${lib.trivial.boolToString isDarwin}; then
      mkdir 78 72
      ln -s ../x/xterm-rex 78/xterm-rex
      ln -s ../r/rex 72/rex
    elif [[ ! -d 78 ]]; then
      ln -s x 78
      ln -s r 72
    fi
  )
''
