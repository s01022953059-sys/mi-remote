#!/usr/bin/env bash
# Create a persistent local self-signed Code Signing certificate in the user's login keychain.
# Signing MiRemoteHelper.app with a fixed certificate preserves macOS TCC permissions
# (Accessibility & Input Monitoring) across future rebuilds.
set -euo pipefail

CERT_NAME="${CERT_NAME:-MiRemoteHelper Local Sign}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_NAME"; then
  echo "Certificate '$CERT_NAME' already exists in $KEYCHAIN"
  exit 0
fi

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

cat > "$TMPD/ext.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign_ext
prompt = no

[dn]
CN = ${CERT_NAME}

[codesign_ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMPD/key.pem" -out "$TMPD/cert.pem" -config "$TMPD/ext.cnf" 2>/dev/null
openssl pkcs12 -export -legacy -out "$TMPD/cert.p12" \
  -inkey "$TMPD/key.pem" -in "$TMPD/cert.pem" -passout pass:localtemp 2>/dev/null

security import "$TMPD/cert.p12" -k "$KEYCHAIN" -P localtemp -T /usr/bin/codesign
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$TMPD/cert.pem" || true
security find-identity -v -p codesigning "$KEYCHAIN"
echo "Done. Re-run ./build.sh to sign with '$CERT_NAME'."
