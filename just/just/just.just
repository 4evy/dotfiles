import '../module.just'

set default-list
# Format the root Justfile and recipe sources
[group('dev')]
fmt: _format

# Report formatting differences without changing the checkout
[group('check')]
check: (_format '--check')

# Just formats only the file selected by --justfile, not its imports or modules
_format *options:
    for file in {{ quote(git_files(['Justfile', ':(top,glob)just/**/*.just'])) }}; do
      [[ -f $file && ! -L $file ]] || continue
      {{ quote(just_executable()) }} --justfile "$file" --fmt {{ quote(options) }} || {
        printf 'Just formatting failed: %s\n' "$file" >&2
        exit 1
      }
    done
