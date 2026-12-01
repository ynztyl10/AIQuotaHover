#!/usr/bin/env bash
set -euo pipefail
umask 077

# A persistent, user-local identity for source builds. This does not install a
# trusted root or grant any Accessibility / third-party Keychain permissions.
signing_dir="${HOME}/Library/Application Support/AIQuotaHover/Signing"
mkdir -p "$signing_dir"
if [[ -f "$signing_dir/identity.sha1" ]]; then
  echo '已有固定本地签名身份，将继续复用。'
  exit 0
fi
# Recover the existing certificate if only the small local settings file was lost.
existing_identities="$(/usr/bin/security find-identity -p codesigning | awk '/"AIQuotaHover Local Development"/{print $2}' | sort -u)"
if [[ -n "$existing_identities" ]]; then
  if [[ "$(printf '%s\n' "$existing_identities" | wc -l | tr -d ' ')" != "1" ]]; then
    echo '发现多个本地签名身份，请显式指定 CODE_SIGN_IDENTITY；不会自动更换证书。' >&2
    exit 1
  fi
  printf '%s\n' "$existing_identities" > "$signing_dir/identity.sha1"
  echo '已恢复已有本地签名身份。'
  exit 0
fi
signing_temp="$(mktemp -d "${TMPDIR:-/tmp}/aiquota-signing.XXXXXX")"
trap 'rm -rf "$signing_temp"' EXIT
cat > "$signing_temp/certificate.cnf" <<'EOF'
[req]
distinguished_name = subject
x509_extensions = extensions
prompt = no
[subject]
CN = AIQuotaHover Local Development
O = AIQuotaHover Local Development
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF
/usr/bin/openssl req -new -newkey rsa:3072 -nodes -x509 -sha256 -days 3650 \
  -config "$signing_temp/certificate.cnf" -keyout "$signing_temp/key.pem" \
  -out "$signing_temp/certificate.pem" 2>/dev/null
/usr/bin/openssl rand -hex 32 > "$signing_temp/password"
/usr/bin/openssl pkcs12 -export -inkey "$signing_temp/key.pem" \
  -in "$signing_temp/certificate.pem" -name 'AIQuotaHover Local Development' \
  -out "$signing_temp/identity.p12" -passout "file:$signing_temp/password"
login_keychain="$(/usr/bin/security default-keychain -d user | sed 's/^[[:space:]]*"//;s/"$//')"
/usr/bin/security import "$signing_temp/identity.p12" -k "$login_keychain" \
  -P "$(cat "$signing_temp/password")" -T /usr/bin/codesign
/usr/bin/openssl x509 -in "$signing_temp/certificate.pem" -noout -fingerprint -sha1 \
  | sed 's/.*=//;s/://g' > "$signing_dir/identity.sha1"
cp "$signing_temp/certificate.pem" "$signing_dir/certificate.pem"
echo '固定本地签名身份已创建，私钥存放在当前用户钥匙串中。'
