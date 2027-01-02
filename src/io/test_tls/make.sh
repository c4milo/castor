#!/usr/bin/env bash
# Makes the certificates for the TLS tests of src/io/ and for test/tls_emulator_test.py. It needs the option -not_before of
# openssl, which OpenSSL 3.4 added.
# They protect nothing: the key is public.
# After a run, correct the SHA-256 in the test "the SHA-256 of each public key" of src/io/server_certificates.zig.
set -euo pipefail
cd "$(dirname "$0")"
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
curve=(-newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes)
for root in root other_root; do
  openssl req -x509 "${curve[@]}" -keyout "$temporary/$root.key" -out "$root.pem" -subj "/CN=castor test $root" -days 36500 \
    -addext basicConstraints=critical,CA:true -addext keyUsage=critical,keyCertSign
done
# The same root, in a certificate that has expired.
openssl req -x509 -new -key "$temporary/root.key" -out expired_root.pem -subj "/CN=castor test root" -not_before 20200101000000Z \
  -not_after 20200102000000Z -addext basicConstraints=critical,CA:true -addext keyUsage=critical,keyCertSign
# The same root again: one is not a CA, one has no key usage, one has a basic constraint that is not critical, and one
# has the X.509 version 1.
openssl req -x509 -new -key "$temporary/root.key" -out not_ca_root.pem -subj "/CN=castor test root" -days 36500 \
  -addext basicConstraints=critical,CA:false -addext keyUsage=critical,keyCertSign
openssl req -x509 -new -key "$temporary/root.key" -out no_key_usage_root.pem -subj "/CN=castor test root" -days 36500 \
  -addext basicConstraints=critical,CA:true
openssl req -x509 -new -key "$temporary/root.key" -out not_critical_root.pem -subj "/CN=castor test root" -days 36500 \
  -addext basicConstraints=CA:true -addext keyUsage=critical,keyCertSign
openssl req -x509v1 -config /dev/null -new -key "$temporary/root.key" -out version_1_root.pem -subj "/CN=castor test root" -days 36500
openssl req "${curve[@]}" -keyout key.pem -out "$temporary/server.csr" -subj "/CN=localhost"
printf 'subjectAltName=DNS:localhost\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' > "$temporary/extensions"
sign() { openssl x509 -req -in "$temporary/server.csr" -CA root.pem -CAkey "$temporary/root.key" -extfile "$temporary/extensions" -out "$1" "${@:2}"; }
sign server.pem -days 36500
sign expired.pem -not_before 20200101000000Z -not_after 20200102000000Z
