#!/bin/bash
# One-time: create a local code-signing identity and trust it, so SpeakToMe keeps its
# Accessibility permission across rebuilds. (Ad-hoc signatures change every build, so macOS
# forgets the grant each time.) Run once:
#
#   bash setup-signing.sh
#
# You'll be asked to approve trusting a certificate for code signing (login password) - that
# is expected and stays entirely on your Mac. Then `bash build.sh` signs with it automatically.
set -e
ID="SpeakToMe Local Signing"
KC="$HOME/Library/Keychains/speaktome-signing.keychain-db"
KCPASS="speaktome"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$ID"; then
  echo "✅ Already set up. Run: bash build.sh"
  exit 0
fi

cat > /tmp/stm_ssl.cnf <<'CNF'
[req]
distinguished_name = dn
[dn]
[v3_code]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:FALSE
CNF

security create-keychain -p "$KCPASS" "$KC" 2>/dev/null || true
security set-keychain-settings "$KC"
security unlock-keychain -p "$KCPASS" "$KC"
security list-keychains -d user -s "$KC" $(security list-keychains -d user | sed 's/"//g')

openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/stm.key -out /tmp/stm.crt -days 3650 \
  -subj "/CN=$ID" -config /tmp/stm_ssl.cnf -extensions v3_code
# OpenSSL 3 needs -legacy for macOS `security` to import the PKCS#12.
openssl pkcs12 -export -legacy -inkey /tmp/stm.key -in /tmp/stm.crt -out /tmp/stm.p12 \
  -passout pass:"$KCPASS" -name "$ID"
security import /tmp/stm.p12 -k "$KC" -P "$KCPASS" -A -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null

echo ">>> Approve the dialog to trust the certificate for code signing. <<<"
security add-trusted-cert -r trustRoot -p codeSign /tmp/stm.crt

rm -f /tmp/stm.key /tmp/stm.crt /tmp/stm.p12 /tmp/stm_ssl.cnf
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$ID"; then
  echo "✅ Done. Rebuild (bash build.sh) and grant Accessibility once more - it sticks from now on."
else
  echo "⚠️  Trust didn't apply. Keychain Access → 'speaktome-signing' keychain → the SpeakToMe cert"
  echo "    → Get Info → Trust → Code Signing: Always Trust, then rebuild."
fi
