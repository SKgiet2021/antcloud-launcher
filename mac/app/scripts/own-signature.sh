#!/bin/bash
# Makes, once, a certificate of our own to sign Antcloud with on this Mac, in a
# keychain of its own. Every build then has the same signature, so macOS keeps the
# permissions, like the microphone. It still asks about the sign-in in the Keychain
# after every build: that goes by the build itself when no Apple team stands behind it.
# It says nothing about who made the app: other Macs treat it like an unsigned one.
set -euo pipefail
keychain="$HOME/Library/Keychains/antcloud-signing.keychain-db"
name="Antcloud Local Signing"
[[ -e "$keychain" ]] && { echo "There is one already: $keychain"; exit 0; }
umask 077
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
word="$(/usr/bin/openssl rand -hex 24)"
cat > "$dir/c.cnf" <<END
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=$name
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
END
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 7300 -nodes -config "$dir/c.cnf" -keyout "$dir/k.pem" -out "$dir/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$dir/k.pem" -in "$dir/c.pem" -name "$name" -out "$dir/i.p12" -passout "pass:$word"
security create-keychain -p "$word" "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p "$word" "$keychain"
security import "$dir/i.p12" -k "$keychain" -P "$word" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$word" "$keychain" >/dev/null
security add-generic-password -U -a "$USER" -s "Antcloud signing keychain" -w "$word"
echo "Ready. The next build uses it."
