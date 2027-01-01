_lint-nix: (_run-files 'deadnix' ['*.nix', ':(exclude)systems/hosts/linux/hardware-configuration.nix'] ['--fail'])
    for file in {{ quote(git_files(['*.nix'])) }}; do
      [[ -f $file && ! -L $file ]] || continue
      nix-instantiate --parse "$file" >/dev/null
    done
    statix check .

_lint-xml: (_run-files 'uv' ['*.plist', '*.xml', '*.plist.in', '*.xml.in'] ['run', '--no-project', '--script', 'home/deploy/check/validate_xml.py'])

_lint-shell-files:
    shell_files=()
    shell_header='^#!.*[[:space:]/](sh|bash)([[:space:]]|$)|^# shellcheck shell=(sh|bash)'
    for file in {{ quote(git_files([])) }}; do
      [[ -f $file && ! -L $file ]] || continue
      case "$file" in
        *.tmpl | *.txt | *.patch) continue ;;
        *.sh | *.sh.in | *.bash) shell_files+=("$file"); continue ;;
      esac
      for ((line = 0; line < 2; ++line)); do
        IFS= read -r header || [[ -n $header ]] || break
        if [[ $header =~ $shell_header ]]; then
          shell_files+=("$file")
          break
        fi
      done < "$file"
    done
    ((${#shell_files[@]} == 0)) && exit
    shellcheck -x "${shell_files[@]}"
