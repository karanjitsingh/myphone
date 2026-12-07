#!/bin/bash
# Signs with a certificate made just for this app, so macOS remembers its permissions between builds.
# It's kept in signing.keychain-db at the top of the project (not in git), apart from your own keychain.
# Usage: sign.sh <file or app>...
set -euo pipefail
K="$(cd "$(dirname "$0")/.." && pwd)/signing.keychain-db"
if [ ! -e "$K" ]; then
  t=$(mktemp -d)
  cat > "$t/c.cnf" <<'C'
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = My Phone
[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$t/c.cnf" -keyout "$t/key.pem" -out "$t/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$t/key.pem" -in "$t/cert.pem" -name "My Phone" -passout pass:myphone -out "$t/id.p12"
  security create-keychain -p myphone "$K"
  security set-keychain-settings "$K" # don't lock by itself
  security import "$t/id.p12" -k "$K" -P myphone -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k myphone "$K" >/dev/null
  rm -r "$t"
fi
security unlock-keychain -p myphone "$K"
id=$(security find-certificate -c "My Phone" -Z "$K" | awk '/SHA-1/ {print $NF}')
# codesign only looks in listed keychains, so list this one just while signing.
before=()
while IFS= read -r l; do l="${l#*\"}"; before+=("${l%\"*}"); done < <(security list-keychains -d user)
trap 'security list-keychains -d user -s "${before[@]}"' EXIT
security list-keychains -d user -s "${before[@]}" "$K"
codesign --force --sign "$id" "$@"
