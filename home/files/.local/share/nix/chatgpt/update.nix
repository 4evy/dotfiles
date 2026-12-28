{
  lib,
  chatgpt,
  coreutils,
  curl,
  gzip,
  libxml2,
  nix,
  nix-update,
  writeShellApplication,
  writeText,
  zstd,
}:
let
  unwrapped = chatgpt.unwrapped or chatgpt;
  # nix-update's flake mode uses a store path reported by metadata, which
  # recent Nix can report without materializing it. Evaluate the current
  # package through an explicit path flake, including after a version edit
  packageSet = writeText "chatgpt-update-packages.nix" ''
    _: (builtins.getFlake ("path:" + builtins.getEnv "PWD")).packages.''${builtins.currentSystem}
  '';
in
writeShellApplication {
  name = "update-chatgpt";
  runtimeInputs = [
    coreutils
    curl
    gzip
    libxml2
    nix
    nix-update
    zstd
  ];
  text = ''
    # Both the owning flake directory and the repository root are supported
    if [ -f home/files/.local/share/nix/chatgpt/flake.nix ]; then
      cd home/files/.local/share/nix/chatgpt
    fi

    update_pin() {
      nix-update --file ${packageSet} --override-filename package.nix \
        --version="$1" chatgpt.unwrapped
    }

    # Renovate has already selected a version, only its hash needs refreshing
    if [ "$#" = 1 ] && [ "$1" = "--version=skip" ]; then
      update_pin skip
      exit 0
    fi

    check_only=false
    case "$#" in
      0) ;;
      1)
        if [ "$1" != "--check" ]; then
          echo "usage: update-chatgpt [--check | --version=skip]" >&2
          exit 2
        fi
        check_only=true
        ;;
      *)
        echo "usage: update-chatgpt [--check | --version=skip]" >&2
        exit 2
        ;;
    esac

    repository_url="https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64"
    repomd="$(mktemp)"
    primary="$(mktemp)"
    trap 'rm -f "$repomd" "$primary"' EXIT

    curl -fsSL "$repository_url/repodata/repomd.xml" -o "$repomd"
    primary_path="$(xmllint --xpath \
      'string(//*[local-name()="data"][@type="primary"]/*[local-name()="location"]/@href)' \
      "$repomd")"
    case "$primary_path" in
      *.xml.zst) curl -fsSL "$repository_url/$primary_path" | zstd -dc > "$primary" ;;
      *.xml.gz) curl -fsSL "$repository_url/$primary_path" | gzip -dc > "$primary" ;;
      *.xml) curl -fsSL "$repository_url/$primary_path" -o "$primary" ;;
      *) echo "Unsupported RPM primary metadata format: $primary_path" >&2; exit 1 ;;
    esac

    version="$(xmllint --xpath \
      'string(//*[local-name()="package"][*[local-name()="name"]="chatgpt"]/*[local-name()="version"]/@ver)' \
      "$primary")"
    location="$(xmllint --xpath \
      'string(//*[local-name()="package"][*[local-name()="name"]="chatgpt"]/*[local-name()="location"]/@href)' \
      "$primary")"
    checksum="$(xmllint --xpath \
      'string(//*[local-name()="package"][*[local-name()="name"]="chatgpt"]/*[local-name()="checksum"][@type="sha256"])' \
      "$primary")"

    if [ -z "$version" ] || [ -z "$location" ] || [ -z "$checksum" ]; then
      echo "The ChatGPT RPM metadata is incomplete" >&2
      exit 1
    fi

    hash="$(nix hash convert --hash-algo sha256 "$checksum")"
    url="$repository_url/$location"
    if [ "$url" != "$repository_url/chatgpt-$version-1.x86_64.rpm" ]; then
      echo "The ChatGPT RPM location no longer matches the package URL" >&2
      exit 1
    fi

    if [ "$version" = ${lib.strings.escapeShellArg unwrapped.version} ] && \
      [ "$url" = ${lib.strings.escapeShellArg unwrapped.src.url} ] && \
      [ "$hash" = ${lib.strings.escapeShellArg unwrapped.src.outputHash} ]; then
      echo "ChatGPT is up to date at $version"
      exit 0
    fi

    if [ "$check_only" = true ]; then
      echo "ChatGPT $version is available; the package has ${unwrapped.version}" >&2
      exit 1
    fi

    # nix-update skips hashing an unchanged explicit version
    if [ "$version" = ${lib.strings.escapeShellArg unwrapped.version} ]; then
      version=skip
    fi
    update_pin "$version"
  '';
}
