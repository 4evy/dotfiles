{ lib }:
{
  /**
    Emit a shell command that prints the SRI hash of a prefetched artifact

    # Inputs
    `url`: one shell-quoted word, such as `''"$url"''`
    `unpack`: hash the unpacked archive instead of the download, defaults to `false`

    The script must have `nix` and `jq` on PATH.

    # Type
    `prefetchHash :: { url :: String, unpack :: Bool ? } -> String`

    # Examples
    `prefetchHash { url = ''"$url"''; }` emits
    `nix --extra-experimental-features nix-command store prefetch-file --json "$url" | jq -er '.hash'`.
  */
  prefetchHash =
    {
      url,
      unpack ? false,
    }:
    "nix --extra-experimental-features nix-command store prefetch-file --json${lib.strings.optionalString unpack " --unpack"} ${url} | jq -er '.hash'";

  /**
    Emit the final step of an updater: replace a file with a command's stdout

    # Inputs
    `target`: one shell-quoted word for an existing regular file
    `command`: a single shell command, optionally ending with a newline

    Requires Bash with errexit and GNU coreutils. Stages beside the target,
    preserves its mode, and replaces the script's EXIT trap to clean up staging.

    # Type
    `replaceFileFromCommand :: { target :: String, command :: String } -> String`

    # Examples
    `replaceFileFromCommand { target = ''"$file"''; command = "jq -n '{}'"; }`
    emits a shell snippet that replaces `$file` with an empty JSON object.
  */
  replaceFileFromCommand =
    { target, command }:
    ''
      staged=$(mktemp ${target}.XXXXXX)
      trap 'rm -f "$staged"' EXIT
      ${lib.strings.removeSuffix "\n" command} > "$staged"
      chmod --reference=${target} "$staged"
      mv "$staged" ${target}
    '';
}
