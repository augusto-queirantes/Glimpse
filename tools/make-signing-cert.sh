#!/bin/bash
# Creates a self-signed code-signing certificate, "Glimpse Local Signing", in the login keychain.
# Signing every build with it keeps the app's identity stable, so macOS keeps its Screen Recording permission.
set -euo pipefail
NAME="Glimpse Local Signing"

if security find-identity -p codesigning | grep -q "$NAME"; then
    echo "\"$NAME\" already exists"
    exit 0
fi

DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT

# /usr/bin/openssl (LibreSSL) writes a PKCS#12 file that `security import` accepts.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem" -subj "/CN=$NAME" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning"
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" \
    -out "$DIR/identity.p12" -passout pass:glimpse

# -T lets codesign use the key without a keychain prompt on every build.
security import "$DIR/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P glimpse -T /usr/bin/codesign
echo "Created \"$NAME\""
