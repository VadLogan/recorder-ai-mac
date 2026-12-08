#!/bin/sh
# Create the self-signed "Recorder Dev" code-signing identity in your login keychain.
# Run once per Mac. scripts/rebuild.sh then signs with it, so the app keeps the same
# identity across rebuilds and macOS keeps its permissions. No trust settings needed:
# the requirement macOS stores pins the certificate itself, not a trusted root.
set -e
NAME="Recorder Dev"
KEYCHAIN=${KEYCHAIN:-login.keychain-db}
if security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists"; exit 0
fi
# macOS LibreSSL: Homebrew OpenSSL 3 writes a .p12 that security import cannot read.
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
  -addext "basicConstraints=critical,CA:false" -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" -passout pass:recorder -out "$TMP/id.p12"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P recorder -T /usr/bin/codesign
echo "Created \"$NAME\". Rebuild with scripts/rebuild.sh"
