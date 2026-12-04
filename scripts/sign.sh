#!/bin/zsh
# Reuse this Mac's local identity: ad-hoc signing invalidates saved consent.
set -euo pipefail
PROJECT_DIR="${0:A:h:h}"
SIGNING_DIR="$PROJECT_DIR/work/signing"
KEYCHAIN="$SIGNING_DIR/YasinJr.keychain-db"
CERTIFICATE="$SIGNING_DIR/YasinJr.pem"
APP="${1:?Usage: sign.sh /path/to/YasinJr.app}"
umask 077
mkdir -p "$SIGNING_DIR"
chmod 700 "$SIGNING_DIR"
prior_keychains=("${(@f)$(security list-keychains -d user | sed -E 's/^ *"(.*)"$/\1/')}")
initialized=true
cleanup() {
  rm -f "$SIGNING_DIR/private.pem" "$SIGNING_DIR/private-rsa.pem"
  if [[ "$initialized" == false ]]; then
    security delete-keychain "$KEYCHAIN"
    rm -f "$CERTIFICATE"
  fi
  security list-keychains -d user -s "${prior_keychains[@]}"
}
trap cleanup EXIT
if [[ ! -f "$KEYCHAIN" ]]; then
  if [[ -f "$CERTIFICATE" ]]; then
    echo "Signing keychain is missing. Restore work/signing from this Mac's backup; do not silently replace its identity." >&2
    exit 1
  fi
  initialized=false
  security create-keychain -p "" "$KEYCHAIN"
  /usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 \
    -subj "/CN=YasinJr Local Development/" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$SIGNING_DIR/private.pem" -out "$CERTIFICATE" 2>/dev/null
  /usr/bin/openssl rsa -in "$SIGNING_DIR/private.pem" -out "$SIGNING_DIR/private-rsa.pem" 2>/dev/null
  security import "$SIGNING_DIR/private-rsa.pem" -k "$KEYCHAIN" -t priv -f openssl -x -T /usr/bin/codesign
  security import "$CERTIFICATE" -k "$KEYCHAIN" -t cert -f pemseq
  initialized=true
  # User-level code-signing trust only; no system or website trust change.
  security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$CERTIFICATE"
fi
# codesign needs the identity in the search list even with --keychain on macOS 26.
# Restore the user's original list on exit, including signing failures.
security list-keychains -d user -s "$KEYCHAIN" "${prior_keychains[@]}"
security unlock-keychain -p "" "$KEYCHAIN"
fingerprint=$(/usr/bin/openssl x509 -in "$CERTIFICATE" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
codesign --force --sign "$fingerprint" --keychain "$KEYCHAIN" --timestamp=none \
  --identifier local.yasinjr.app "$APP"
codesign --verify --deep --strict "$APP"
