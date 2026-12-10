#!/bin/bash
# Creates the self-signed code-signing certificate scripts/bundle.sh signs with.
#
# macOS ties privacy grants (Files and Folders, removable volumes) to the app's code
# signature. An ad-hoc signature changes on every build, so each update asks again.
# A fixed certificate keeps the identity stable. Run once; does nothing if it exists.
#
# Usage:
#   scripts/macos-signing-cert.sh              # add to the login keychain
#   scripts/macos-signing-cert.sh signing.p12  # also save a .p12 for the CI secrets
#
# Env: SIGN_IDENTITY (default "Murah Player Local Signing"), KEYCHAIN (default login keychain).
set -euo pipefail

NAME="${SIGN_IDENTITY:-Murah Player Local Signing}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
P12_OUT="${1:-}"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "'$NAME' is already in $KEYCHAIN"
    exit 0
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/murah-signing.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# /usr/bin/openssl (LibreSSL) writes a .p12 that `security import` accepts; OpenSSL 3 needs -legacy.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -sha256 \
    -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -passout "pass:$PASS" -out "$TMP/signing.p12"

security import "$TMP/signing.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created '$NAME' in $KEYCHAIN"

if [ -n "$P12_OUT" ]; then
    cp "$TMP/signing.p12" "$P12_OUT"
    chmod 600 "$P12_OUT"
    # The password goes to a private file, never to the terminal or shell history.
    (umask 077 && printf '%s' "$PASS" > "$P12_OUT.password")
    echo "Saved $P12_OUT and its password in $P12_OUT.password"
    echo "Store both as GitHub secrets, then delete both files:"
    echo "  base64 -i $P12_OUT | gh secret set MACOS_CERT_P12"
    echo "  gh secret set MACOS_CERT_PASSWORD < $P12_OUT.password"
fi
