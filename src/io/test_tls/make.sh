#!/usr/bin/env bash
# Makes the certificates for the TLS tests of src/io/ and for test/tls_emulator_test.py. It needs the option -not_before of
# openssl, which OpenSSL 3.4 added.
# They protect nothing: the key is public.
set -euo pipefail
cd "$(dirname "$0")"
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
curve=(-newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes)
for root in root other_root; do
  openssl req -x509 "${curve[@]}" -keyout "$temporary/$root.key" -out "$root.pem" -subj "/CN=castor test $root" -days 36500 \
    -addext basicConstraints=critical,CA:true -addext keyUsage=critical,keyCertSign
done
openssl req "${curve[@]}" -keyout key.pem -out "$temporary/server.csr" -subj "/CN=localhost"
printf 'subjectAltName=DNS:localhost\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' > "$temporary/extensions"
sign() { openssl x509 -req -in "$temporary/server.csr" -CA root.pem -CAkey "$temporary/root.key" -extfile "$temporary/extensions" -out "$1" "${@:2}"; }
sign server.pem -days 36500
sign expired.pem -not_before 20200101000000Z -not_after 20200102000000Z
