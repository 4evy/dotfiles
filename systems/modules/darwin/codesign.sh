#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

fail() {
	printf 'dotfiles-codesign: %s\n' "$*" >&2
	exit 1
}
usage() {
	printf '%s\n' 'Usage: dotfiles-codesign BUNDLE [--identity NAME] [--keychain PATH]' \
		'       [--administrator-trust] [--entitlements PATH] [--shallow]'
}

identity='Kanata Local Code Signing'
keychain=/Library/Keychains/System.keychain
trust=()
depth=(--deep)
entitlements=
bundle=
while (($#)); do
	case $1 in
		-h | --help)
			usage
			exit 0
			;;
		--identity | --keychain | --entitlements)
			(($# >= 2)) || fail "Missing argument for $1"
			printf -v "${1#--}" '%s' "$2"
			shift
			;;
		--identity=*) identity=${1#*=} ;;
		--keychain=*) keychain=${1#*=} ;;
		--entitlements=*) entitlements=${1#*=} ;;
		--administrator-trust) trust=(-d) ;;
		--shallow) depth=() ;;
		--)
			shift
			break
			;;
		-*) fail "Unknown option: $1" ;;
		*)
			[[ -z $bundle ]] || fail 'Expected one bundle'
			bundle=$1
			;;
	esac
	shift
done
if (($# == 1)) && [[ -z $bundle ]]; then
	bundle=$1
	shift
fi
[[ -n $bundle && $# == 0 ]] || fail 'Expected one bundle'
[[ -d $bundle ]] || fail "application bundle does not exist: $bundle"
[[ -n $identity && $identity != *$'\n'* && $identity != *$'\r'* ]] || fail 'Invalid signing identity'
[[ -z $entitlements || -f $entitlements ]] || fail "entitlements do not exist: $entitlements"

codesign=/usr/bin/codesign
security=/usr/bin/security
authority_matches() {
	"$codesign" -dvv -- "$bundle" 2>&1 | grep -Fx "Authority=$identity" >/dev/null
}
verify() { "$codesign" --verify --deep --strict -- "$bundle"; }
has_identity() {
	local line pattern='^[[:space:]]*[0-9]+\) [0-9A-F]{40} "(.*)"$' identities
	identities=$("$security" find-identity -v -p codesigning "$keychain") ||
		fail "could not query signing identities in $keychain"
	while IFS= read -r line; do
		if [[ $line =~ $pattern && ${BASH_REMATCH[1]} == "$identity" ]]; then return 0; fi
	done <<<"$identities"
	return 1
}

# Keep private key material in a scoped directory even on cancellation
create_identity() (
	umask 077
	local dir
	dir=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-codesign.XXXXXXXX")
	trap 'rm -rf "$dir"' EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	export SIGNING_CN=$identity
	cat >"$dir/config" <<'EOF'
[ req ]
distinguished_name = dn
x509_extensions = v3_req
prompt = no
[ dn ]
CN = $ENV::SIGNING_CN
[ v3_req ]
keyUsage = critical, digitalSignature
extendedKeyUsage = codeSigning
basicConstraints = critical, CA:false
EOF
	openssl req -newkey rsa:3072 -noenc -keyout "$dir/key" -x509 -sha256 \
		-days 3650 -out "$dir/cert" -config "$dir/config"
	"$security" import "$dir/key" -k "$keychain" -T "$codesign" >/dev/null
	"$security" add-trusted-cert "${trust[@]}" -r trustRoot -p codeSign -k "$keychain" "$dir/cert"
)

# Explicit entitlements must be applied even to an already signed bundle
if [[ -z $entitlements ]] && authority_matches && verify 2>/dev/null; then exit 0; fi
[[ -f $keychain ]] || fail "code-signing keychain does not exist: $keychain"
if ! has_identity; then
	create_identity
	has_identity || fail "created code-signing identity is invalid: $identity"
fi
metadata=('--preserve-metadata=identifier,entitlements')
if [[ -n $entitlements ]]; then
	metadata=(--preserve-metadata=identifier --entitlements "$entitlements")
fi
"$codesign" "${depth[@]}" --force --keychain "$keychain" --options runtime \
	"${metadata[@]}" --sign "$identity" --timestamp=none -- "$bundle"
verify
authority_matches || fail "bundle did not retain code-signing identity $identity: $bundle"
