#!/bin/bash
# Runs `castor` as a person does, and compares what it prints and its exit status.
# Usage: command_test.sh <castor>
# bash 3.2 of macOS does not stop at a `[[ ]]` that fails, so each one has `|| exit 1`.
set -euo pipefail

castor=$(realpath "$1")
repository=$(cd "$(dirname "$0")/.." && pwd)
test_keys=$repository/src/boot
work=$(mktemp -d)
readonly work
trap 'rm -rf "$work"' EXIT
cd "$work"

# expect <status> <expected output, both streams> <arguments of castor>...
expect() {
  local status=0 expected=$2 wanted=$1 output
  shift 2
  output=$("$castor" "$@" 2>&1) || status=$?
  if [[ $status != "$wanted" || $output != "$expected" ]]; then
    printf 'castor %s\nexpected %s:\n%s\ngot %s:\n%s\n' "$*" "$wanted" "$expected" "$status" "$output" >&2
    exit 1
  fi
}

# expect_usage <first line> <arguments of castor>...
expect_usage() {
  local first=$1
  shift
  expect 2 "$first"$'\n\n'"$usage" "$@"
}

mkdir app
# The first 20 bytes of a program for Linux on amd64.
printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\2\0\76\0' > app/server
cat > app/image.star <<'STAR'
oci_image(name = "web", files = {"/bin/server": "server"}, architecture = "amd64", entrypoint = ["/bin/server"])
STAR
echo > app/empty.star

usage=$("$castor" help)
expect 0 "$usage" build --help
expect_usage 'castor: No command'
expect_usage 'castor: Unknown command: bild' bild app/image.star
expect_usage 'castor: Unknown option: --force' build app/image.star --force
expect_usage 'castor: show needs a file' show
expect_usage 'castor: apply needs a file' apply
expect_usage 'castor: identity needs a file' identity
expect_usage 'castor: --dry-run takes no value' apply --dry-run=true app/image.star
expect_usage 'castor: Unexpected argument: more' apply app/image.star --dry-run more
expect_usage 'castor: Unknown option: --dry-run' show --dry-run app/image.star
expect_usage 'castor: Unknown command: compare' compare app/image.star
expect_usage 'castor: Unexpected argument: more' apply --dry-run app/image.star more
expect_usage 'castor: build needs a folder to write the images into' build app/image.star
expect_usage 'castor: Unexpected argument: more' build app/image.star out more

expect 0 "$usage" adopt --help
expect_usage 'castor: Unknown option: --all' adopt --all
expect_usage 'castor: --region needs a value' adopt --region
expect_usage 'castor: Give only one of --vpc, --id and --tag' adopt --vpc vpc-0123456789abcdef0 --tag team=web
expect_usage 'castor: adopt needs a filter. Give --region, --vpc, --id or --tag' adopt
expect_usage 'castor: Unexpected argument: web.star' adopt --region us-east-1 web.star

expect 1 'castor: app/empty.star declares no image. Declare one with oci_image' build app/empty.star out
expect 0 '0 resources' show app/empty.star
expect 0 '0 changed, 0 the same. castor restarted no host' apply app/empty.star

# With --arguments, castor calls main with the values of a JSON file.
cat > app/main.star <<'STAR'
def main(name: str, zone: str = "US-EAST-04A") -> None:
    project(name = "files")
    coreweave.object_storage_bucket(name = name, zone = zone)
STAR
echo '{"name": "files"}' > values.json
shown=$("$castor" show app/main.star --arguments values.json)
[[ $shown == *'coreweave.object_storage_bucket "files"'*'1 resource' ]] || exit 1
[[ $("$castor" show --arguments - app/main.star < values.json) == "$shown" ]] || exit 1
[[ $("$castor" apply --dry-run --arguments values.json app/main.star) == *'· 1 not compared' ]] || exit 1
expect 1 'castor: app/main.star declares no image. Declare one with oci_image' build --arguments values.json app/main.star out
# castor hides a value that main gives to mask, also when the text has a mistake.
cat > app/masked.star <<'STAR'
def main(script: str, is_wrong: bool = False) -> None:
    project(name = "web")
    region = aws.region(account = aws.account(name = "a", id = "222222222222"), name = "us-east-1")
    vpc = aws.vpc(name = "a", region = region, cidr_block = "10.0.0.0/16")
    group = aws.security_group(name = "a", vpc = vpc, description = "a", ingress = [], egress = [])
    aws.launch_template(name = "web", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask(script.format() if is_wrong else script))
STAR
echo '{"script": "#!/bin/sh\necho {hunter2}"}' > masked.json
echo '{"script": "#!/bin/sh\necho {hunter2}", "is_wrong": true}' > masked_wrong.json
for option in '' --json; do
    shown=$("$castor" show $option --arguments masked.json app/masked.star 2>&1)
    [[ $shown == *masked* && $shown != *hunter2* ]] || exit 1
    shown=$("$castor" show $option --arguments masked_wrong.json app/masked.star 2>&1) && exit 1
    [[ $shown == *'The text in mask() has a mistake'* && $shown != *hunter2* ]] || exit 1
done
# Without the option, castor says that it did not call main.
skipped='castor: app/main.star declares nothing. It has a function main, which castor calls only with --arguments <values.json>'
expect 0 "$skipped"$'\n0 resources' show app/main.star
expect 1 "$skipped" build app/main.star out
[[ $("$castor" show --json app/main.star 2> errors) == '{"type":"summary","resources":0,"images":0,"data_sources":0,"unchecked":0}' && $(< errors) == "$skipped" ]] || exit 1
# A main from another file, or one that is not a function, gives no warning.
echo 'load("main.star", "main")' > app/other.star
expect 0 '0 resources' show app/other.star
echo 'main = 5' > app/other.star
expect 0 '0 resources' show app/other.star
echo '{"name": 5, "zones": []}' > wrong.json
expect 1 '{"type":"error","kind":"arguments","message":"main: unexpected keyword argument zones (did you mean zone?)","file":"app/main.star","line":1,"column":1,"headline":"Unexpected keyword argument zones","function":"main","help":"Did you mean zone?"}
{"type":"error","kind":"arguments","message":"main: for parameter name: got int, want str","file":"app/main.star","line":1,"column":10,"headline":"name has the wrong type","function":"main","parameter":"name","note":"got int, want str"}' show --json --arguments wrong.json app/main.star
expect 1 '{"type":"error","kind":"evaluation","message":"the file defines no function main","file":"app/empty.star","headline":"The file defines no function main"}' show --json --arguments values.json app/empty.star
# The message does not show the text of the file.
echo '{"name": hunter2}' > wrong.json
expect 1 'castor: cannot read wrong.json: it is not correct JSON, at line 1, column 10' show --arguments wrong.json app/main.star
expect 1 'castor: cannot read the standard input: it is not correct JSON, at line 1, column 10' show --arguments - app/main.star < wrong.json
expect 1 '{"type":"error","kind":"read","message":"it is not correct JSON, at line 1, column 10","file":"-"}' show --json --arguments - app/main.star < wrong.json
expect 1 'castor: cannot read none.json: there is no such file' show --arguments none.json app/main.star
head -c 1048577 /dev/zero > large.json
expect 1 'castor: cannot read large.json: it has more than 1048576 bytes' show --arguments large.json app/main.star
expect 1 'castor: cannot read the standard input: it has more than 1048576 bytes' show --arguments - app/main.star < large.json
expect_usage 'castor: --arguments needs a JSON file, or - for the standard input' show app/main.star --arguments
expect_usage 'castor: --arguments needs a JSON file, or - for the standard input' show --arguments --json app/main.star
expect_usage 'castor: Give --arguments only once' show --arguments values.json --arguments values.json app/main.star

# apply and identity must not call AWS, and must not read the files with the credentials of the person.
unset ${!AWS_@}
export HOME=$work/home
mkdir -p home/.aws
printf '[default]\naws_access_key_id = ASIAHOME\naws_secret_access_key = hunter2\naws_session_token = hunter2\n' > home/.aws/credentials
expect 1 '{"type":"error","kind":"connection","reason":"no_endpoint","provider":"aws","message":"castor does not call AWS yet","help":"Set AWS_ENDPOINT_URL to the URL of an emulator on this computer, such as http://127.0.0.1:4566"}' apply --dry-run --json app/empty.star
# connection <message> <arguments of castor>... expects the message, and a status of 1.
connection() {
  local message=$1 output
  shift
  output=$("$castor" "$@" 2>&1) && exit 1
  [[ $output == *"✗ $message"* && $output != *hunter2* ]] || { printf 'expected %s, got %s\n' "$message" "$output" >&2; exit 1; }
}
cat > app/two.star <<'STAR'
production = aws.account(name = "production", id = "111122223333")
aws.region(account = production, name = "us-east-1")
aws.region(account = production, name = "eu-west-1")
aws.account(name = "test", id = "444455556666")
coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")
project(name = "files")
STAR
connection 'castor does not call AWS yet' apply --dry-run app/two.star
for url in https://ec2.us-east-1.amazonaws.com http://192.0.2.1:5000 http://127.0.0.1.example.com:5000; do
  AWS_ENDPOINT_URL=$url connection 'AWS_ENDPOINT_URL is not the http URL of this computer' identity app/two.star
done
# The standard output of adopt has only code, and with --json one stream.
failure=$("$castor" adopt --region us-east-1 2>stderr) && exit 1
[[ -z $failure && $(<stderr) == *'✗ castor does not call AWS yet'*'castor adopted nothing' ]] || { printf 'got %s\n' "$failure$(<stderr)" >&2; exit 1; }
expect 1 '{"type":"error","kind":"connection","reason":"no_endpoint","provider":"aws","message":"castor does not call AWS yet","help":"Set AWS_ENDPOINT_URL to the URL of an emulator on this computer, such as http://127.0.0.1:4566"}' adopt --json --region us-east-1
# castor compares nothing of CoreWeave yet, so a file with no resource of AWS needs no emulator.
printf '%s\n' 'coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")' 'project(name = "files")' > app/coreweave.star
expect 0 'CoreWeave

 · coreweave.object_storage_bucket files  coreweave.star:1

· 1 not compared' apply --dry-run app/coreweave.star
# Without --dry-run, castor must not look as if it changed a provider.
expect 1 'castor: cannot apply: castor cannot change coreweave.object_storage_bucket yet. Put the resources of Redfish into a file of their own, or give --dry-run to compare all of them' apply app/coreweave.star
expect 0 'CoreWeave
    castor does not connect to CoreWeave yet

castor checked nothing, because the files name no account of AWS' identity app/coreweave.star
expect 0 '{"type":"provider","provider":"coreweave","status":"not_supported"}
{"type":"summary","ready":0,"failed":0}' identity --json app/coreweave.star
# The root folder must have the file in it.
mkdir other_root
[[ $("$castor" apply --dry-run --root . app/coreweave.star) == *'· 1 not compared' ]] || exit 1
expect 1 "castor: cannot read app/coreweave.star: it is not in the root folder $(pwd -P)/other_root, the folder of --root. Give --root a folder above the file" apply --dry-run --root other_root app/coreweave.star
expect 1 'castor: cannot read absent: there is no such file' apply --dry-run --root absent app/coreweave.star
expect_usage 'castor: --root needs a folder' apply --dry-run app/coreweave.star --root
expect_usage 'castor: Give --root only once' apply --dry-run --root . --root . app/coreweave.star
expect_usage 'castor: Unknown option: --root' show --root . app/coreweave.star
# A file with resources needs a project.
echo 'coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")' > app/no_project.star
for command in show identity 'apply --dry-run'; do
  refused=$("$castor" $command app/no_project.star 2>&1) && exit 1
  [[ $refused == *'The files declare resources, but no project'*'no_project.star:1:1'*'Add this line to the file'*'project(name = "shop")'* ]] || { printf 'got %s\n' "$refused" >&2; exit 1; }
done
# Nothing listens on port 1.
export AWS_ENDPOINT_URL=http://127.0.0.1:1
expect 1 'AWS
    first credentials
        ✗ No variable names credentials for AWS
            help      Set AWS_SHARED_CREDENTIALS_FILE to a file with temporary credentials of the emulator. castor reads no default file

CoreWeave
    castor does not connect to CoreWeave yet

0 of 3 regions are ready' identity app/two.star
# A resource of AWS gives no block for CoreWeave.
cat > app/vpc.star <<'STAR'
project(name = "web")
production = aws.account(name = "production", id = "111122223333")
virginia = aws.region(account = production, name = "us-east-1")
aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
STAR
expect 1 'AWS
    first credentials
        ✗ No variable names credentials for AWS
            help      Set AWS_SHARED_CREDENTIALS_FILE to a file with temporary credentials of the emulator. castor reads no default file

0 of 1 region is ready' identity app/vpc.star
AWS_PROFILE=default connection 'No variable names credentials for AWS' apply --dry-run app/two.star
AWS_SHARED_CREDENTIALS_FILE=none connection 'castor cannot read the file in AWS_SHARED_CREDENTIALS_FILE' apply --dry-run app/two.star
failure=$(AWS_SHARED_CREDENTIALS_FILE=home/.aws/credentials AWS_PROFILE=web "$castor" apply --dry-run app/two.star 2>&1) && exit 1
[[ $failure == 'AWS
    first credentials
        ✗ The file does not have the profile
            source    AWS_SHARED_CREDENTIALS_FILE
            file      home/.aws/credentials
            profile   web
            help      Correct AWS_PROFILE, or add the profile to the file.
                      Without that variable, castor takes the profile default

castor compared nothing, because 3 of 3 regions are not ready' ]] || { printf 'got %s\n' "$failure" >&2; exit 1; }
export AWS_ACCESS_KEY_ID=ASIAEXAMPLE AWS_SECRET_ACCESS_KEY=hunter2
connection 'The credentials have no session token' identity app/two.star
AWS_SESSION_TOKEN=hunter2 connection 'Nothing listens on the address in AWS_ENDPOINT_URL' identity app/two.star
AWS_SESSION_TOKEN=hunter2 AWS_ROLE_SESSION_NAME='a b' connection 'AWS_ROLE_SESSION_NAME is not a name that AWS takes' identity app/two.star
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
# A program that prints a secret at the wrong place.
printf '[profile ci]\ncredential_process = /bin/sh -c "echo hunter2; echo hunter2 >&2; exit 3"\n' > config
AWS_CONFIG_FILE=config AWS_PROFILE=ci connection 'The program of credential_process failed' identity app/two.star
unset AWS_ENDPOINT_URL

# The log of a run must not have a secret that somebody put into a file.
cat > app/secret.star <<'STAR'
production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
aws.secrets_manager_secret(name = "web", region = virginia, secret_string = "hunter2")
STAR
refused=$("$castor" show app/secret.star 2>&1) && exit 1
[[ $refused == *'secret_string has the wrong type'*'secret_string = "*******")'* && $refused != *hunter2* ]] || exit 1
cat > app/secret.star <<'STAR'
coreweave.observability_telemetry_relay_endpoint_s3(
    slug = "logs",
    credentials = {"secret_access_key": "hunter2"},
)
STAR
refused=$("$castor" show app/secret.star 2>&1) && exit 1
[[ $refused == *'Unexpected keyword argument credentials'*'credentials = {"*****************": "*******"}'* && $refused != *hunter2* ]] || exit 1
printf 'password = \\\n    "hunter2" + 5\n' > app/secret.star
refused=$("$castor" show app/secret.star 2>&1) && exit 1
[[ $refused == *'"*******" + 5'* && $refused != *hunter2* ]] || exit 1

# A secret in a string of several lines, above the wrong value.
printf 'x = dict(password = \"\"\"\nhunter2\n\"\"\", size =\n 1 + \"a\")\n' > app/secret.star
for command in show fmt; do
  "$castor" $command app/secret.star > refused 2>&1 || true
  ! grep -q hunter2 refused || exit 1
done
# castor fmt shows a line of the file too.
printf 'password = "hunter2" = 1\n' > app/secret.star
refused=$("$castor" fmt app/secret.star 2>&1) && exit 1
[[ $refused == *'password = "*******" = 1'* && $refused != *hunter2* ]] || exit 1
# The key of a VPN tunnel, with the name of the EC2 API and with that of CloudFormation.
for name in pre_shared_key PreSharedKey; do
  echo "VpnTunnelOptionsSpecification($name = \"hunter2\")" > app/secret.star
  refused=$("$castor" show app/secret.star 2>&1) && exit 1
  [[ $refused == *"$name = \"*******\")"* && $refused != *hunter2* ]] || exit 1
  echo "VpnTunnelOptionsSpecification($name = \"hunter2\" 5)" > app/secret.star
  for command in show fmt; do
    refused=$("$castor" $command app/secret.star 2>&1) && exit 1
    [[ $refused == *'secret.star:1:'* && $refused != *hunter2* ]] || exit 1
  done
done
# This argument has no secret, so the line stays readable.
echo 'VpnTunnelOptionsSpecification(pre_shared_key_storage = "Standard")' > app/secret.star
refused=$("$castor" show app/secret.star 2>&1) && exit 1
[[ $refused == *'pre_shared_key_storage = "Standard")'* ]] || exit 1

refused=$("$castor" build app/image.star out 2>&1) && exit 1
[[ $refused == *'✗ app/server: it is not executable'*'help  Run chmod +x on it'* ]] || exit 1
[[ ! -e out ]] || exit 1

chmod +x app/server
digest=sha256:95764f200d09ebccb57fd0a15492acf4f5a2c166879acd0863c26d18effbe71b
expect 0 "$digest  out/web" build app/image.star out
[[ -f out/web/blobs/sha256/${digest#sha256:} ]] || exit 1
[[ $("$castor" show app/image.star) == *"digest       = \"$digest\""*$'\n1 image' ]] || exit 1

mkdir site site/web
echo mine > site/web/notes
expect 1 'castor: cannot write site/web: the folder has files that castor did not write. Choose another folder, or empty this one' build app/image.star site

# put <offset> <bytes, as printf writes them> writes into the kernel. pe.zig says what each place is.
put() { printf "$2" | dd of=app/kernel bs=1 seek="$1" conv=notrunc 2> /dev/null; }
head -c 1024 /dev/zero > app/kernel
put 0 MZ
put 60 '\100'
put 64 'PE\0\0\144\206\1'
put 84 '\360'
put 88 '\13\2'
put 121 '\20\0\0\0\2'
put 132 '\3'
put 145 '\40\0\0\0\2'
put 156 '\12'
put 196 '\20'
cp "$test_keys/test_certificate.pem" app/certificate.pem
cat > app/iso.star <<'STAR'
server = oci_image(name = "server", files = {"/bin/server": "server"}, architecture = "amd64", entrypoint = ["/bin/server"])
iso_image(name = "server", images = [server], kernels = {"amd64": "kernel"}, cmdline = "console=ttyS0", certificate = "certificate.pem")
STAR
refuse_key() {
  local reason=$1
  shift
  expect 1 "castor: $reason" build "$@" app/iso.star keys_out
  [[ ! -e keys_out ]] || exit 1
}
refuse_key 'server.iso needs the private key of the certificate app/certificate.pem. Give its path with --secure-boot-key <key file>'
refuse_key 'cannot sign with none.pem: there is no such file' --secure-boot-key none.pem
refuse_key 'cannot sign with app/certificate.pem: it has no complete PRIVATE KEY block in PEM form. To convert an RSA key, run openssl pkey -in <key file> -out <new file>' --secure-boot-key app/certificate.pem
echo '-----BEGIN ENCRYPTED PRIVATE KEY-----' > encrypted.pem
refuse_key 'cannot sign with encrypted.pem: a password protects it, and castor cannot ask for one' --secure-boot-key encrypted.pem
expect_usage 'castor: --secure-boot-key needs the file of a private key' build app/iso.star out --secure-boot-key
expect_usage 'castor: Give --secure-boot-key only once' build --secure-boot-key a.pem --secure-boot-key b.pem app/iso.star out
expect_usage 'castor: Unknown option: --secure-boot-key' show --secure-boot-key key.pem app/iso.star
expect 1 'castor: the file declares no ISO image, and no disk image with a certificate, so leave out --secure-boot-key' build --secure-boot-key key.pem app/image.star out
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out other.pem 2> /dev/null
refuse_key 'cannot sign server.iso with other.pem: it is not the RSA private key of the certificate app/certificate.pem' --secure-boot-key other.pem
# No message shows a private key, even when somebody writes its text in place of a path.
printf -- '-----BEGIN PRIVATE KEY-----\nhunter2\n-----END PRIVATE KEY-----\n' > key.pem
key_text=$(< key.pem)
sed 's/certificate.pem/..\/key.pem/' app/iso.star > app/key_path.star
for name in certificate cmdline note; do
  { head -n 1 app/iso.star; printf 'iso_image(\n    name = "server", %s = """%s""",\n    images = 5,\n)\n' "$name" "$key_text"; } > "app/key_$name.star"
done
{ head -n 1 app/iso.star; printf 'iso_image(name = "server", images = [server], kernels = {"amd64": "kernel"}, certificate = """%s""")\n' "$key_text"; } > app/key_text.star
one_line=${key_text//$'\n'/}
sed "s|\"kernel\"|\"$one_line\"|" app/iso.star > app/key_kernel.star
sed "s|\"amd64\": |\"$one_line\": |" app/iso.star > app/key_architecture.star
sed "s|iso_image(name = \"server\"|iso_image(name = \"$one_line\"|" app/iso.star > app/key_name.star
for file in app/key_*.star; do
  for option in '' --json; do
    refused=$("$castor" show $option "$file" 2>&1) && exit 1
    [[ -n $refused && $refused != *hunter2* ]] || { printf '%s\n' "$refused" >&2; exit 1; }
  done
done
pem_refusal='castor: An argument has the text of a PEM file. Give the path of the file'
for argument in "$key_text" "a comment $key_text" "--secure-boot-key=$key_text" $'hunter2\n-----END PRIVATE KEY-----'; do
  expect_usage "$pem_refusal" build app/iso.star out --secure-boot-key "$argument"
  expect_usage "$pem_refusal" build app/iso.star "$argument"
  expect_usage "$pem_refusal" fmt "$argument"
  expect_usage "$pem_refusal" "$argument"
done
expect_usage 'castor: Unknown option: --secure-boot-key' build app/iso.star out --secure-boot-key=hunter2
refuse_key 'cannot sign server.iso with key.pem: it is not the RSA private key of the certificate app/certificate.pem' --secure-boot-key key.pem
# The same files give the same ISO image on each computer. A change of a program in src/io/boot_programs/, a new
# release of Zig or a new stdx changes this digest.
iso_digest=sha256:633470e49bdf4f15d8d4c15805403294d526abe0e1bedb9f731a84872a958e07
for folder in iso iso iso_again; do
  expect 0 "$digest  $folder/server"$'\n'"$iso_digest  $folder/server.iso" build --secure-boot-key "$test_keys/test_key.pem" app/iso.star "$folder"
done
cmp iso/server.iso iso_again/server.iso
[[ $("$castor" show app/iso.star) == *'iso_image "server"  # iso.star:2'*$'\n2 images' ]] || exit 1

# A disk image without a certificate needs no key. One with a certificate needs the key, as an ISO image does.
cat > app/disk.star <<'STAR'
server = oci_image(name = "server", files = {"/bin/server": "server"}, architecture = "amd64", entrypoint = ["/bin/server"])
disk_image(name = "plain", image = server, kernel = "kernel", cmdline = "console=ttyS0")
STAR
{ cat app/disk.star; echo 'disk_image(name = "signed", image = server, kernel = "kernel", cmdline = "console=ttyS0", certificate = "certificate.pem")'; } > app/signed_disk.star
disk_digest=sha256:099bfba431dc037695040cda6f28ebe9514cb903e303baff79641c85694769a6
signed_disk_digest=sha256:25021e92bebf0f68189e839869e163713e5aad5ed7efaad85a3d83bbe6c56832
for folder in disk disk_again; do
  expect 0 "$digest  $folder/server"$'\n'"$disk_digest  $folder/plain.img" build app/disk.star "$folder"
done
cmp disk/plain.img disk_again/plain.img
# The disk has 1 GiB, and castor does not write its zeros.
[[ $(du -k disk/plain.img | cut -f 1) -lt 102400 ]] || exit 1
expect 0 "$digest  disk/server"$'\n'"$disk_digest  disk/plain.img"$'\n'"$signed_disk_digest  disk/signed.img" build --secure-boot-key "$test_keys/test_key.pem" app/signed_disk.star disk
expect 1 'castor: signed.img needs the private key of the certificate app/certificate.pem. Give its path with --secure-boot-key <key file>' build app/signed_disk.star keys_out
expect 1 'castor: cannot sign signed.img with other.pem: it is not the RSA private key of the certificate app/certificate.pem' build --secure-boot-key other.pem app/signed_disk.star keys_out
[[ ! -e keys_out ]] || exit 1
expect 1 'castor: the file declares no ISO image, and no disk image with a certificate, so leave out --secure-boot-key' build --secure-boot-key key.pem app/disk.star out

# The example needs a program, a kernel and a certificate, and the repository has none of its own.
mkdir -p rack/build rack/machines
cp "$repository"/examples/{install_images,ami,container_registry,host_system}.star rack/
for architecture in amd64 arm64; do
  cp app/server rack/build/server-$architecture
  cp app/kernel rack/build/vmlinuz-$architecture
done
# The number of the architecture arm64, in a program for Linux and in a kernel.
printf '\267' | dd of=rack/build/server-arm64 bs=1 seek=18 conv=notrunc 2> /dev/null
printf '\144\252' | dd of=rack/build/vmlinuz-arm64 bs=1 seek=68 conv=notrunc 2> /dev/null
cp app/certificate.pem rack/secure_boot.pem
for machine in web1 web2; do echo "name = \"$machine\"" > "rack/machines/$machine.toml"; done
"$castor" show rack/install_images.star > install_images.txt
diff -u "$repository/examples/install_images.txt" install_images.txt
"$castor" build --secure-boot-key "$test_keys/test_key.pem" rack/install_images.star rack_out > build.txt
[[ $(cut -d ' ' -f 3 build.txt | tr '\n' ' ') == 'rack_out/web1-amd64 rack_out/web1-arm64 rack_out/web2-amd64 rack_out/web2-arm64 rack_out/web1.iso rack_out/web2.iso ' ]] || exit 1
# castor knows the name of the AMI before it compiles the kernel, and without a container program.
env -u HOME -u XDG_CACHE_HOME PATH=/none "$castor" show rack/ami.star > ami.txt
diff -u "$repository/examples/ami.txt" ami.txt
"$castor" show rack/container_registry.star > container_registry.txt
diff -u "$repository/examples/container_registry.txt" container_registry.txt
# The layer of an image is a tar file with a root file system.
cat > rack/root.star <<'STAR'
oci_image(name = "root", files = {"/usr/lib/systemd/systemd": "build/server-amd64"}, architecture = "amd64", entrypoint = ["/usr/lib/systemd/systemd"])
STAR
"$castor" build rack/root.star root_out > root.txt
for blob in root_out/root/blobs/sha256/*; do
  if tar -tf "$blob" > /dev/null 2>&1; then cp "$blob" rack/build/root.tar; fi
done
cp app/kernel rack/build/vmlinuz
mkdir rack/host
printf '[Match]\nType=ether\n\n[Network]\nDHCP=yes\n' > rack/host/10-dhcp.network
echo 'pool pool.ntp.org iburst' > rack/host/our.sources
echo 'nameserver 192.0.2.53' > rack/host/resolv.conf
"$castor" show rack/host_system.star > host_system.txt
diff -u "$repository/examples/host_system.txt" host_system.txt
"$castor" build --secure-boot-key "$test_keys/test_key.pem" rack/host_system.star host_out > build.txt
[[ $(cut -d ' ' -f 3 build.txt | tr '\n' ' ') == 'host_out/host host_out/host.iso ' ]] || exit 1
cp -R "$repository/examples/container_host.star" "$repository/examples/container_host" rack/
cp app/server rack/build/agent
"$castor" show rack/container_host.star > container_host.txt
diff -u "$repository/examples/container_host.txt" container_host.txt

# A kernel that castor compiles. The test runs a program in place of Docker, which only copies a finished kernel.
mkdir -p gateway/build tools
cp "$repository/examples/compiled_kernel.star" gateway/
cp app/server gateway/build/gateway
cp app/certificate.pem gateway/secure_boot.pem
echo 'name = "gateway"' > gateway/gateway.toml
"$castor" show gateway/compiled_kernel.star > compiled_kernel.txt
diff -u "$repository/examples/compiled_kernel.txt" compiled_kernel.txt
cat > tools/docker <<SH
#!/bin/bash
[[ \$1 != --version ]] || exit 0
echo "\$(basename "\$0") \$*" >> "$PWD/calls"
case \$1 in
  build)
    echo 'the progress of the container'
    cat Dockerfile kernel.config > "$PWD/recipe"
    [[ ! -e "$PWD/fails" ]] || exit 1
    echo sha256:123 > image
    ;;
  run) cat "$PWD/app/\$(< "$PWD/result")" ;;
esac
SH
chmod +x tools/docker
echo kernel > result
build_gateway() { XDG_CACHE_HOME=$PWD/cache PATH=$1:/usr/bin:/bin "$castor" build "${@:3}" --secure-boot-key "$test_keys/test_key.pem" gateway/compiled_kernel.star "$2"; }
refuse_gateway() {
  local reason=$1
  shift
  refused=$(build_gateway "$1" gateway_out "${@:2}" 2>&1) && exit 1
  [[ $refused == *"castor: cannot compile Linux "*" for amd64: $reason" && ! -e gateway_out && -z $(ls cache/castor/kernels) ]] || { printf '%s\n' "$refused" >&2; exit 1; }
}
# Without a container program. The folder /usr/bin of some computers has one.
if [[ ! -x /usr/bin/docker && ! -x /usr/bin/podman ]]; then
  refuse_gateway 'this needs Docker or Podman, and this computer has neither. Install one, or give the image the path of a finished kernel' "$PWD/none"
  refuse_gateway 'this computer has no podman. Install it, or leave out --container-program' "$PWD/tools" --container-program podman
fi
touch fails
refuse_gateway 'docker failed. Look above for a line with "castor:", which says what to change. When there is none, the last error of docker says why' "$PWD/tools"
rm fails
echo server > result
refuse_gateway 'the result is not a kernel that UEFI can start. Check the options in config' "$PWD/tools"
echo large > result
cp app/kernel app/large
dd if=/dev/zero of=app/large bs=1 count=1 seek=$((128 << 20)) conv=notrunc 2> /dev/null
refuse_gateway 'the result has more than 128 MiB. Leave out some options' "$PWD/tools"
echo kernel > result
# The kernel and the files are too large only together. castor knows it after it compiled the kernel, and before it writes.
dd if=/dev/zero of=app/large bs=1 count=1 seek=$((1000 << 20)) 2> /dev/null
sed -e 's/"kernel"}/linux_kernel()}/' -e 's|files *= {|&"/large": "large", |' app/iso.star > app/large.star
cp app/kernel kernel_copy
dd if=/dev/zero of=app/kernel bs=1 count=1 seek=$((30 << 20)) conv=notrunc 2> /dev/null
refused=$(XDG_CACHE_HOME=$PWD/large_cache PATH=$PWD/tools:/usr/bin:/bin "$castor" build --secure-boot-key "$test_keys/test_key.pem" app/large.star large_out 2>&1) && exit 1
[[ $refused == *'the kernel and the files of the image have more than 1024 MiB together, and the system must fit in memory' && ! -e large_out ]] || { printf '%s\n' "$refused" >&2; exit 1; }
mv kernel_copy app/kernel
rm -r app/large app/large.star large_cache
# castor signs what is in the cache, so another user must not write there.
chmod 755 cache/castor/kernels
refused=$(build_gateway "$PWD/tools" gateway_out 2>&1) && exit 1
[[ $refused == 'castor: cannot open the cache of the kernels: other users have access to its folder castor/kernels, '* && ! -e gateway_out ]] || { printf '%s\n' "$refused" >&2; exit 1; }
chmod 700 cache/castor/kernels
: > calls
# The second build finds the kernel in the cache.
for folder in gateway_one gateway_two; do
  built=$(build_gateway "$PWD/tools" $folder 2> errors)
  [[ $(cut -d ' ' -f 3 <<< "$built" | tr '\n' ' ') == "$folder/vpn-gateway $folder/vpn-gateway.iso " ]] || exit 1
done
cmp gateway_one/vpn-gateway.iso gateway_two/vpn-gateway.iso
run='docker run --rm --network none sha256:123'
sha256=$(grep -oE '[0-9a-f]{64}' "$repository/src/linux_kernel/linux_kernel.zig" | head -n 1)
arguments="--build-arg LINUX_VERSION=7.3.11 --build-arg LINUX_SHA256=$sha256 --build-arg LINUX_ARCHITECTURE=x86_64 --build-arg LINUX_IMAGE=arch/x86/boot/bzImage"
[[ $(< calls) == "docker build --file Dockerfile --iidfile image $arguments --load ."$'\n'"$run" && ! -s errors ]] || exit 1
grep -qxF 'CONFIG_WIREGUARD=y' recipe && grep -qxF '# CONFIG_XFS_FS is not set' recipe && ! grep -qF 'CONFIG_XFS_FS=y' recipe || exit 1
# A kernel that is not complete, as after a loss of power. castor compiles it again.
cached=$(echo cache/castor/kernels/*)
head -c 100 "$cached" > cut && cat cut > "$cached"
build_gateway "$PWD/tools" gateway_one > /dev/null 2>&1
[[ $(tail -n 1 calls) == "$run" ]] && cmp "$cached" app/kernel && cmp gateway_one/vpn-gateway.iso gateway_two/vpn-gateway.iso || exit 1
# The disk image of an AMI gets a kernel for the architecture of its OCI image.
cp rack/build/vmlinuz-arm64 app/kernel-arm64
echo kernel-arm64 > result
build_ami() { XDG_CACHE_HOME=$PWD/cache PATH=$PWD/tools:/usr/bin:/bin "$castor" build rack/ami.star "$1"; }
: > calls
for folder in ami_one ami_two; do
  built=$(build_ami $folder 2> errors)
  [[ $(cut -d ' ' -f 3 <<< "$built" | tr '\n' ' ') == "$folder/web $folder/web.img " ]] || exit 1
done
cmp ami_one/web.img ami_two/web.img
[[ $(wc -l < calls) -eq 2 && $(head -n 1 calls) == *' LINUX_ARCHITECTURE=arm64 '* && ! -s errors ]] || exit 1
# The disk is the same as one with the path of that kernel.
sed 's|linux_kernel()|"build/vmlinuz-arm64"|' rack/ami.star > rack/finished.star
"$castor" build rack/finished.star finished > /dev/null
# A new version of castor must not change this name without a reason, because a new name is a new AMI.
[[ $("$castor" show rack/finished.star) == *'"web-e8097be9c71553821fd59141f925a21e4f28ae4e88ba28ff50bb48ab17202795"'* ]] || exit 1
cmp ami_one/web.img finished/web.img
# The kernel and the files of a disk are too large only together.
dd if=/dev/zero of=app/large bs=1 count=1 seek=$((1000 << 20)) 2> /dev/null
cp app/kernel app/kernel-large
dd if=/dev/zero of=app/kernel-large bs=1 count=1 seek=$((30 << 20)) conv=notrunc 2> /dev/null
echo kernel-large > result
sed -e 's/kernel = "kernel"/kernel = linux_kernel()/' -e 's|files = {|&"/large": "large", |' app/disk.star > app/large.star
refused=$(XDG_CACHE_HOME=$PWD/large_cache PATH=$PWD/tools:/usr/bin:/bin "$castor" build app/large.star large_out 2>&1) && exit 1
[[ $refused == *'castor: cannot write plain.img: for amd64, the kernel and the files of the image have more than 1024 MiB together, and the system must fit in memory' && ! -e large_out ]] || { printf '%s\n' "$refused" >&2; exit 1; }
rm -r app/large app/kernel-large app/large.star large_cache ami_one ami_two finished
echo kernel > result
mv tools/docker tools/podman
rm -r cache
build_gateway "$PWD/tools" gateway_one --container-program podman > /dev/null 2>&1
[[ $(tail -n 1 calls) == 'podman run '* ]] || exit 1
expect_usage 'castor: --container-program takes docker or podman, and not lxc' build --container-program lxc app/iso.star out
expect_usage 'castor: --container-program needs docker or podman' build --container-program
expect_usage 'castor: Give --container-program only once' build --container-program docker --container-program podman app/iso.star out
expect 1 'castor: no ISO image and no disk image of the file has a linux_kernel, so leave out --container-program' build --container-program docker app/image.star no_kernel
[[ ! -e no_kernel ]] || exit 1
expect_usage 'castor: Unknown option: --container-program' show --container-program docker app/iso.star
sed 's/"kernel"}/linux_kernel()}/' app/iso.star > app/no_cache.star
refused=$(env -u HOME -u XDG_CACHE_HOME "$castor" build --secure-boot-key "$test_keys/test_key.pem" app/no_cache.star no_cache 2>&1) && exit 1
[[ $refused == 'castor: cannot open the cache of the kernels: HOME is not set to an absolute path. Set HOME, or set XDG_CACHE_HOME to an absolute path' ]] || exit 1

ln -s empty.star app/link.star
# The person names this file, so it can be a link.
expect 0 '0 resources' show app/link.star

mkdir other
rm -r out/web
ln -s ../other out/web
expect 1 'castor: cannot write out/web: a part of the path is a file or a symbolic link, and not a folder' build app/image.star out
[[ -z $(ls other) ]] || exit 1

expect_usage 'castor: fmt needs a file or a folder' fmt
expect_usage 'castor: fmt needs a file or a folder' fmt --check
expect_usage 'castor: Unknown option: --force' fmt --force app
mkdir -p files/deep files/.hidden
printf 'f(a=1,long_name=2,)\n' > files/deep/a.star
cp files/deep/a.star files/.hidden/a.star
cp files/deep/a.star files/a.txt
cp files/deep/a.star outside.star
ln -s ../outside.star files/link.star
chmod 600 files/deep/a.star
expect 1 'files/deep/a.star' fmt --check files
[[ $(< files/deep/a.star) == 'f(a=1,long_name=2,)' ]] || exit 1
expect 0 'files/deep/a.star' fmt files
formatted=$'f(\n    a         = 1,\n    long_name = 2,\n)'
[[ $(< files/deep/a.star) == "$formatted" && $(ls -l files/deep/a.star) == -rw-------* ]] || exit 1
expect 0 '' fmt --check files
# Only the file changed that is neither hidden, nor behind a link, nor of another type.
for file in files/.hidden/a.star files/a.txt outside.star; do [[ $(< "$file") == 'f(a=1,long_name=2,)' ]] || exit 1; done
expect 1 'castor: cannot read none: there is no such file' fmt none
# A mistake in one file does not stop the others, and that file stays as it is.
printf 'x = = 1\n' > files/deep/b.star
printf 'x=1\n' > files/deep/c.star
refused=$("$castor" fmt files 2>&1) && exit 1
[[ $refused == *"Got '='"*'files/deep/b.star:1:5'* && $refused == *'files/deep/c.star'* && $(< files/deep/b.star) == 'x = = 1' ]] || exit 1
# With --json, the standard output has the mistakes too, and the standard error has nothing of castor.
json=$("$castor" show --json app/image.star 2> errors)
[[ $json == '{"type":"image","function":"oci_image",'*'"digest":"'"$digest"'"}'$'\n''{"type":"summary","resources":0,"images":1,"data_sources":0,"unchecked":0}' && ! -s errors ]] || exit 1
[[ $("$castor" show app/image.star --json) == "$json" ]] || exit 1
expect 1 '{"type":"error","kind":"read","message":"there is no such file","file":"none.star"}' show --json none.star
expect 1 '{"type":"error","kind":"syntax","message":"got '"'='"', want primary expression","file":"files/deep/b.star","line":1,"column":5,"headline":"Got '"'='"', want primary expression"}' show --json files/deep/b.star
printf 'load("none.star", "x")\n' > loads.star
expect 1 '{"type":"error","kind":"evaluation","message":"cannot load none.star: no such module","file":"loads.star","line":1,"column":6,"headline":"Cannot load none.star: there is no such file","reason":"there is no such file"}' show --json loads.star
expect 1 'castor: cannot read : there is no such file' build '' out
expect_usage 'castor: Unknown option: --json' build --json app/image.star out
expect_usage 'castor: Unknown option: --json' fmt --json files
# castor formats the files in the order of their paths, and its messages have the same order.
mkdir -p order/b
for file in order/{d,a,b/z,b/a,c}.star; do printf 'x=1\n' > "$file"; done
expect 1 $'order/a.star\norder/b/a.star\norder/b/z.star\norder/c.star\norder/d.star' fmt --check order
printf 'x = = 1\n' > a.star
refused=$("$castor" fmt a.star none 2>&1) && exit 1
[[ $refused == *"Got '='"*$'\ncastor: cannot read none: there is no such file' ]] || exit 1
# castor could not read a file of more than 1 MiB again, so it does not write one.
yes 'f(a=1,long_name=2,)' | head -n 50000 > large.star || true
cp large.star source.star
expect 1 'castor: cannot format large.star: the result would have more than 1048576 bytes' fmt large.star
cmp large.star source.star

# The standard output decides about its colors, and not the standard error. Each terminal here belongs to `script`.
printf 'aws.route53_hosted_zone(name = "example.com", account = aws.account(name = "a", id = "222222222222"))\nproject(name = "web")\n' > zone.star
in_terminal() {
  if [[ $(uname) == Darwin ]]; then
    script -q /dev/null bash -c "$1" "$castor" < /dev/null
  else
    script -qec "bash -c '$1' '$castor'" /dev/null < /dev/null
  fi
}
escape=$'\x1b['
unset NO_COLOR CLICOLOR_FORCE
export TERM=xterm
plain=$("$castor" show zone.star)
[[ $plain != *"$escape"* ]] || exit 1
[[ $(in_terminal '"$0" show zone.star 2> errors') == *"$escape"* ]] || exit 1
[[ $(in_terminal '"$0" show zone.star | cat') != *"$escape"* ]] || exit 1
[[ $(NO_COLOR='' in_terminal '"$0" show zone.star') == *"$escape"* ]] || exit 1
for no_color in 0 1; do [[ $(NO_COLOR=$no_color in_terminal '"$0" show zone.star') != *"$escape"* ]] || exit 1; done
[[ $(TERM=dumb in_terminal '"$0" show zone.star') != *"$escape"* ]] || exit 1
[[ $(CLICOLOR_FORCE=1 TERM=dumb "$castor" show zone.star) == *"$escape"* ]] || exit 1
for force in '' 0; do [[ $(CLICOLOR_FORCE=$force "$castor" show zone.star) == "$plain" ]] || exit 1; done
[[ $(CLICOLOR_FORCE=1 NO_COLOR=1 "$castor" show zone.star) == "$plain" ]] || exit 1
