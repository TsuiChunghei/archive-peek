#!/bin/bash
#
# Creates the local code-signing certificate that TrashPeek is signed with.
#
# Why this exists
# ---------------
# With ad-hoc signing ("Sign to Run Locally") the app's designated requirement is
# literally `cdhash H"<hash of the binary>"`. Every rebuild changes that hash, so macOS
# sees a brand-new program and silently discards the Full Disk Access grant — which
# TrashPeek cannot work without.
#
# Signing with a real certificate makes the requirement
#     identifier "com.archivepeek.TrashPeek" and certificate root = H"<cert hash>"
# which is stable across rebuilds, so the grant sticks.
#
# This is a self-signed, local-only certificate: no Apple Developer account, no
# notarisation, and it is trusted for Code Signing in the *user* keychain only.
# It is not suitable for distribution to other machines.
#
# Usage:
#   Scripts/setup-signing-cert.sh            # create + trust the certificate
#   Scripts/setup-signing-cert.sh --status   # show current signing identity
#   Scripts/setup-signing-cert.sh --remove   # delete it again
#
set -euo pipefail

CERT_CN="TrashPeek Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

show_status() {
    echo "Signing identities (codesigning):"
    security find-identity -v -p codesigning || true
    echo
    echo "Trust settings mentioning this certificate:"
    security dump-trust-settings 2>/dev/null | grep -A4 "$CERT_CN" || echo "  (not trusted)"
}

case "${1:-}" in
    --status)
        show_status
        exit 0
        ;;
    --remove)
        echo "Removing trust and certificate for '$CERT_CN'..."
        security remove-trusted-cert -p codeSign "$CERT_CN" 2>/dev/null || true
        # Delete by common name; there is no single-key delete that matches reliably.
        security find-certificate -c "$CERT_CN" -a -Z 2>/dev/null |
            awk '/SHA-1 hash/ {print $3}' |
            while read -r hash; do
                security delete-certificate -Z "$hash" 2>/dev/null || true
            done
        echo "Done. Rebuilds will fall back to ad-hoc signing until you rerun this script."
        exit 0
        ;;
esac

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT_CN"; then
    echo "Certificate '$CERT_CN' already exists — nothing to do."
    show_status
    exit 0
fi

echo "Generating a self-signed code-signing certificate (10 years)..."

cat > "$WORKDIR/openssl.cnf" <<'EOF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_codesign

[dn]
CN = TrashPeek Local Signing
OU = TRASHPEEKLOCAL
O  = TrashPeek Local Development
C  = CN

[v3_codesign]
basicConstraints = critical,CA:false
keyUsage         = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORKDIR/key.pem" -out "$WORKDIR/cert.pem" -days 3650 \
    -config "$WORKDIR/openssl.cnf" 2>/dev/null

# Legacy PKCS#12 encryption: `security import` rejects the modern OpenSSL 3 defaults.
# A non-empty password is required — an empty -P is dropped by the shell.
P12_PASS="trashpeek-local"
openssl pkcs12 -export -out "$WORKDIR/cert.p12" \
    -inkey "$WORKDIR/key.pem" -in "$WORKDIR/cert.pem" \
    -passout "pass:$P12_PASS" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 2>/dev/null

echo "Importing into the login keychain..."
security import "$WORKDIR/cert.p12" -k "$KEYCHAIN" -f pkcs12 \
    -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security

echo "Trusting it for Code Signing (user domain, no sudo needed)..."
# Note: `-d` would target the admin domain and needs sudo. Without it this lands in
# the user domain, which is enough for local code signing.
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORKDIR/cert.pem"

echo
show_status
echo
echo "Done. Rebuild TrashPeek and grant Full Disk Access once — it will now persist."
