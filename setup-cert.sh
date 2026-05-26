#!/bin/bash
#
# Create a self-signed code-signing certificate and import it into the login
# keychain so build.sh can produce a stably-signed .app. Stability matters
# because TCC permission grants (Accessibility, Automation, etc.) are bound
# to the signing identity — ad-hoc signing falls back to cdhash and loses
# every grant on every rebuild.
#
# Run this ONCE. After that, build.sh picks up the cert automatically.

set -e

CERT_NAME="RemoteBlack Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

echo "=== Setting up self-signed code-signing cert: $CERT_NAME ==="

if security find-certificate -c "$CERT_NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    probe="$(mktemp)"
    if codesign -s "$CERT_NAME" "$probe" >/dev/null 2>&1; then
        echo "Identity already exists and codesign can use it."
        rm -f "$probe"
        exit 0
    fi
    rm -f "$probe"
    echo "Cert present but codesign cannot use it. Re-importing."
fi

WORK_DIR="$(mktemp -d)"
trap "rm -rf $WORK_DIR" EXIT
cd "$WORK_DIR"

openssl req -new -x509 -newkey rsa:2048 -nodes \
    -keyout key.pem -out cert.pem -days 3650 \
    -subj "/CN=$CERT_NAME" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" \
    2>/dev/null

# -legacy + -macalg sha1 are REQUIRED on OpenSSL 3.x so Apple's Security
# framework can verify the MAC. Empty password also fails on OpenSSL 3.6+.
P12_PASS="remoteblack-transient"
openssl pkcs12 -export -out cert.p12 \
    -inkey key.pem -in cert.pem \
    -name "$CERT_NAME" \
    -passout "pass:$P12_PASS" \
    -legacy -macalg sha1

security import cert.p12 -k "$KEYCHAIN" \
    -T /usr/bin/codesign -P "$P12_PASS"

security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" \
    >/dev/null 2>&1 || true

probe="$(mktemp)"
if codesign -s "$CERT_NAME" "$probe" 2>&1; then
    echo ""
    echo "Identity imported and codesign verified."
    codesign -dvv "$probe" 2>&1 | grep -E "Authority|Identifier" || true
    rm -f "$probe"
else
    rm -f "$probe"
    echo "codesign could not use the identity. Open Keychain Access,"
    echo "find '$CERT_NAME' under 'My Certificates', and ensure its"
    echo "private key trust is set to Always Allow for codesign."
    exit 1
fi

echo ""
echo "Next: run ./build.sh — it will detect and use this identity."
