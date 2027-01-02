#!/bin/bash
# Runs `castor apply` and `castor run` against the BMC of fake_bmc_server.zig, over HTTP and HTTPS on this computer. One dry
# run also reads AWS from fake_ec2_server.zig.
# Usage: redfish_test.sh <castor> <fake_bmc> <fake_ec2> <folder with the certificates>
# bash 3.2 of macOS does not stop at a `[[ ]]` that fails, so each one has `|| exit 1`.
set -euo pipefail

castor=$(realpath "$1")
fake_bmc=$(realpath "$2")
fake_ec2=$(realpath "$3")
certificates=$(realpath "$4")
folder=$(mktemp -d)
server=
ec2_server=
stop() { if [[ -n $server ]]; then kill "$server" 2> /dev/null || true; wait "$server" 2> /dev/null || true; fi; server=; }
trap 'stop; if [[ -n $ec2_server ]]; then kill "$ec2_server" 2> /dev/null || true; wait "$ec2_server" 2> /dev/null || true; fi; rm -rf "$folder"' EXIT
umask 077
trap 'echo "redfish_test.sh: line $LINENO failed" >&2' ERR
cd "$folder"

run() { env -i PATH="$PATH" HOME="$folder" CASTOR_SECRETS_KEY_FILE="${key_file:-$folder/secrets.key}" ${aws[@]+"${aws[@]}"} "$castor" "$@"; }

# wait_for_port <file>
wait_for_port() {
  local tries=0
  until [[ -e $1 ]]; do
    if (( ++tries > 100 )); then echo "no server wrote $1" >&2; exit 1; fi
    sleep 0.1
  done
}

# start <arguments of fake_bmc after the file>... Starts a new BMC, and writes the file that declares its host.
start() {
  stop
  rm -f port
  : > requests
  "$fake_bmc" port "$@" >> requests &
  server=$!
  wait_for_port port
  write_file "${scheme:-http}://127.0.0.1:$(< port)"
}

write_file() {
  cat > rack.star <<STAR
project(name = "rack")
bmc = redfish.service(name = "bmc-1", url = "$1", username = "castor", password = encrypted_secret(file = "secrets.json", names = ["${key:-bmc}"])${tls:-})
host = redfish.computer_system(name = "web-1", service = bmc, serial_number = "${serial_number:-EXAMPLE1}")
redfish.virtual_media(system = host, image = "https://images.example.com/web-1.iso")
${second_host:-}
STAR
}

# expect <status> <expected output, both streams> <arguments of castor>...
expect() {
  local status=0 expected=$2 wanted=$1 output
  shift 2
  output=$(run "$@" 2>&1) || status=$?
  if [[ $status != "$wanted" || $output != "$expected" ]]; then
    printf 'castor %s\nexpected %s:\n%s\ngot %s:\n%s\n' "$*" "$wanted" "$expected" "$status" "$output" >&2
    exit 1
  fi
  if [[ $output == *hunter2* || $output == *a-token* ]]; then echo 'castor printed a secret' >&2; exit 1; fi
}

# expect_requests <requests>... The ones that change something since `start`, without the login and the logout.
expect_requests() {
  local actual wanted
  actual=$(grep -v '/SessionService/' requests || true)
  wanted=$(printf '%s\n' "$@")
  if [[ $actual != "$wanted" ]]; then printf 'expected these requests:\n%s\ngot:\n%s\n' "$wanted" "$actual" >&2; exit 1; fi
  # castor logs out as often as it logs in.
  [[ $(grep -c '^POST .*/Sessions ' requests) == "$(grep -c '^DELETE ' requests)" ]] || { echo 'a session stayed open' >&2; exit 1; }
}

image=https://images.example.com/web-1.iso
old=https://images.example.com/old.iso
insert='POST /redfish/v1/Drives/Cd/Insert {"Image":"'$image'"}'
boot='PATCH /redfish/v1/Systems/1 {"Boot":{"BootSourceOverrideEnabled":"Once","BootSourceOverrideTarget":"Cd"}}'
cancel='PATCH /redfish/v1/Systems/1 {"Boot":{"BootSourceOverrideEnabled":"Disabled"}}'
reset='POST /redfish/v1/Systems/1/Actions/ComputerSystem.Reset {"ResetType":"'

run secrets keygen ana > /dev/null 2>&1
run secrets set secrets.json bmc <<< hunter2 2> /dev/null
run secrets set secrets.json wrong <<< hunter3 2> /dev/null

# An empty drive.
start On ''
expect 0 'Redfish

 + redfish.virtual_media web-1  rack.star:4

= 2 unchanged, + 1 new' apply --dry-run rack.star
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: the drive is empty. Run castor apply first' run rack.star web-1 boot_iso
expect_requests
expect 0 "web-1: inserted $image"$'\n''1 changed, 0 unchanged. castor restarted no host' apply rack.star
expect 0 '0 changed, 1 unchanged. castor restarted no host' apply rack.star
expect_requests "$insert"
expect 0 'Redfish

= 3 unchanged' apply --dry-run rack.star

# The boot from the image, of a host that is on.
expect 0 "web-1: the BMC accepted the restart (GracefulRestart). The next boot starts from $image"$'\n''A BMC cannot say which system started, so look at the console of the host' run rack.star web-1 boot_iso
expect_requests "$insert" "$boot" "${reset}GracefulRestart\"}"
expect 0 '{"type":"action","action":"boot_iso","host":"web-1","image":"'$image'","reset_type":"ForceRestart"}' run --json --force rack.star web-1 boot_iso
expect 1 'castor: cannot run: the file declares no redfish.virtual_media for a host with the name web-2' run rack.star web-2 boot_iso

# Another image, in a host that is off.
start Off "$old"
expect 0 'Redfish

 ~ redfish.virtual_media web-1  rack.star:4
     image  "'$old'" → "'$image'"

= 2 unchanged, ~ 1 to change' apply --dry-run rack.star
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: the drive has another image than the file. Run castor apply first' run rack.star web-1 boot_iso
expect_requests
expect 0 '{"type":"change","function":"redfish.virtual_media","name":null,"file":"rack.star","line":4,"column":22,"host":"web-1","operation":"replace","previous_image":"'$old'","is_previous_image_hidden":false,"image":"'$image'"}
{"type":"summary","changed":1,"same":0}' apply --json rack.star
start Off "$old"
expect 0 "web-1: replaced $old with $image"$'\n''1 changed, 0 unchanged. castor restarted no host' apply rack.star
expect 0 "web-1: the BMC accepted the start (On). The next boot starts from $image"$'\n''A BMC cannot say which system started, so look at the console of the host' run --force rack.star web-1 boot_iso
expect_requests 'POST /redfish/v1/Drives/Cd/Eject {}' "$insert" "$boot" "${reset}On\"}"

# castor restores the old boot device when the host does not restart. Otherwise a later restart would start the image.
start On "$image" refuses_reset
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: it refused POST /redfish/v1/Systems/1/Actions/ComputerSystem.Reset with the status 400: the host is busy. castor restored the old boot device' run rack.star web-1 boot_iso
expect_requests "$boot" "${reset}GracefulRestart\"}" "$cancel"

# The host can restart in this case, so the message must not say that nothing happened.
start On "$image" loses_reset_answer
output=$(run run rack.star web-1 boot_iso 2>&1) && exit 1
[[ $output == *'the connection failed ('*'. castor does not know whether the host restarts now, so look at its console. castor restored the old boot device' ]] || { echo "$output" >&2; exit 1; }
expect_requests "$boot" "${reset}GracefulRestart\"}" "$cancel"

start On "$image" refuses_reset ignores_restore
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: it refused POST /redfish/v1/Systems/1/Actions/ComputerSystem.Reset with the status 400: the host is busy. The next restart of the host can start from the image, because castor could not restore the old boot device. Before anybody restarts the host, turn off the one-time boot in the web interface of the BMC' run rack.star web-1 boot_iso

start On "$image" refuses_boot
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: it refused PATCH /redfish/v1/Systems/1 with the status 400: Boot is read-only' run rack.star web-1 boot_iso
expect_requests "$boot"

# A URL that castor did not write can have a login.
start On 'https://user:other-password@images.example.com/old.iso'
output=$(run apply --dry-run rack.star)
[[ $output == *'image  "(hidden URL, because it can have a password)"'* && $output != *other-password* ]] || exit 1
output=$(run apply --json --dry-run rack.star)
[[ $output == *'"actual":"(hidden URL, because it can have a password)"'* && $output != *other-password* ]] || exit 1
output=$(run apply --json rack.star)
[[ $output == *'"previous_image":null,"is_previous_image_hidden":true'* && $output != *other-password* ]] || exit 1
# A BMC can also put the password of castor into it.
start On 'https://images.example.com/hunter2.iso'
expect 0 "web-1: replaced (hidden URL, because it can have a password) with $image"$'\n''1 changed, 0 unchanged. castor restarted no host' apply rack.star

# A failure after the eject says so, and how far castor came.
start On "$old" refuses_insert
expect 1 'castor: cannot apply: web-1, at the BMC bmc-1: it refused POST /redfish/v1/Drives/Cd/Insert with the status 403: no license. castor had already ejected the old image. Before this host, castor changed 0. Run castor apply again to continue' apply rack.star
expect_requests 'POST /redfish/v1/Drives/Cd/Eject {}' "$insert"

# Each mistake stops castor before a change.
start On "$old"
serial_number=EXAMPLE9 write_file "http://127.0.0.1:$(< port)"
expect 1 'castor: cannot apply: web-1, at the BMC bmc-1: the BMC has no host with this serial_number and uuid. It has one with the serial number EXAMPLE2 and the UUID none' apply rack.star
expect 1 'castor: cannot compare: web-1, at the BMC bmc-1: the BMC has no host with this serial_number and uuid. It has one with the serial number EXAMPLE2 and the UUID none' apply --dry-run rack.star
expect 1 'castor: cannot run: web-1, at the BMC bmc-1: the BMC has no host with this serial_number and uuid. It has one with the serial number EXAMPLE2 and the UUID none' run rack.star web-1 boot_iso
expect_requests
: > requests
key=wrong write_file "http://127.0.0.1:$(< port)"
expect 1 'castor: cannot apply: the BMC bmc-1: it refused the login with the status 401. Correct username in the file, or write the password again with castor secrets set. castor does not try again, because a BMC can lock the account' apply rack.star
[[ $(grep -c '^POST' requests) -eq 1 ]] || exit 1
# Without sessions, each request has the password. One wrong try must be enough, also with two hosts at the BMC.
second_host='redfish.virtual_media(system = redfish.computer_system(name = "web-2", service = bmc, serial_number = "EXAMPLE2"), image = "https://images.example.com/web-2.iso")'
key=wrong start On '' no_sessions
[[ $(run apply rack.star 2>&1 | grep -c 'refused the login') -eq 1 ]] || exit 1
[[ $(grep -c 'a refused login' requests) -eq 1 ]] || exit 1
# The same host twice, once by its serial number and once by its UUID.
second_host='redfish.virtual_media(system = redfish.computer_system(name = "web-2", service = bmc, uuid = "38947555-7742-3448-3784-823347823834"), image = "https://images.example.com/web-2.iso")'
start On ''
expect 1 'castor: cannot apply: web-2, at the BMC bmc-1: it is the same host as web-1 of the file. Declare each host once' apply rack.star
expect_requests
second_host=

# HTTPS. The certificate names localhost and not the address, because castor compares only its key.
cp "$certificates"/{server,expired,root,key}.pem .
exception='bmc-1: allow_classical_key_exchange lets this BMC use a key exchange that a quantum computer could break'
tls=', certificate = "server.pem"' scheme=https start On "$old" over_tls
expect 0 "web-1: replaced $old with $image"$'\n''1 changed, 0 unchanged. castor restarted no host' apply rack.star
expect 0 "web-1: the BMC accepted the restart (GracefulRestart). The next boot starts from $image"$'\n''A BMC cannot say which system started, so look at the console of the host' run rack.star web-1 boot_iso
expect_requests 'POST /redfish/v1/Drives/Cd/Eject {}' "$insert" "$boot" "${reset}GracefulRestart\"}"
# castor does not read the dates.
tls=', certificate = "expired.pem"' write_file "https://127.0.0.1:$(< port)"
expect 0 '0 changed, 1 unchanged. castor restarted no host' apply rack.star
# The output names each BMC with the exception.
tls=', certificate = "server.pem", allow_classical_key_exchange = True' write_file "https://127.0.0.1:$(< port)"
expect 0 "$exception"$'\n''0 changed, 1 unchanged. castor restarted no host' apply rack.star
expect 0 "$exception"$'\nRedfish\n\n= 3 unchanged' apply --dry-run rack.star
expect 0 '{"type":"warning","kind":"classical_key_exchange","message":"'"${exception#bmc-1: }"'","function":"redfish.service","name":"bmc-1","file":"rack.star","line":2,"column":22}
{"type":"summary","changed":0,"same":1}' apply --json rack.star
output=$(run run --json rack.star web-1 boot_iso)
[[ $output == '{"type":"warning",'*$'\n{"type":"action",'* ]] || exit 1
[[ $(run show rack.star) == *'allow_classical_key_exchange = True'* ]] || exit 1
# Another server, or the certificate of the authority, gets no request.
: > requests
tls=', certificate = "root.pem"' write_file "https://127.0.0.1:$(< port)"
expect 1 'castor: cannot apply: the BMC bmc-1: it has another certificate than root.pem, so castor sent no password. Compare the file with the certificate that the web interface of the BMC shows. It must be the certificate of the BMC itself, and not the one of the authority that signed it. If they are the same, the certificate breaks a rule of X.509, for example with the version 1 or the serial number 0. Make a new one in the BMC' apply rack.star
[[ ! -s requests ]] || exit 1
# What castor refuses before the first request.
tls= write_file 'https://192.0.2.10'
expect 1 '{"type":"error","kind":"apply","message":"the BMC bmc-1: it has no certificate. castor needs the certificate of a BMC, because it cannot check an IP address with the authorities of your computer yet. Save the certificate in a PEM file, and give its path as certificate","file":"rack.star","line":2,"column":22,"service":"bmc-1"}' apply --dry-run --json rack.star
tls=', certificate = "server.pem"' write_file 'https://web-1.example.com'
expect 1 'castor: cannot run: rack.star:2:22: the BMC bmc-1: url has the name web-1.example.com, and castor cannot look up the name of a BMC yet. Write the IP address of the BMC' run rack.star web-1 boot_iso
tls=', certificate = "none.pem"' write_file 'https://192.0.2.10'
expect 1 'castor: cannot apply: rack.star:2:22: the BMC bmc-1: castor cannot use none.pem: there is no such file' apply rack.star
tls=', certificate = "key.pem"' write_file 'https://192.0.2.10'
expect 1 'castor: cannot apply: rack.star:2:22: the BMC bmc-1: castor cannot use key.pem: it must have 1 to 4 certificates in the PEM format, and nothing else, such as a private key' apply rack.star
tls=', certificate = "server.pem"' scheme=https start On "$old" closes_connections
expect 1 'castor: cannot apply: the BMC bmc-1: it accepted the connection, but closed it during the TLS handshake. Check that the port in the url of the redfish.service is the one for HTTPS. If it is, the BMC probably has no TLS 1.3, or no key exchange that castor accepts. Update its firmware. If the BMC has TLS 1.3, allow_classical_key_exchange = True lets it use an older key exchange. Somebody who records the connection could then read the password with a future quantum computer' apply rack.star
stop
expect 1 'castor: cannot apply: the BMC bmc-1: castor could not connect to it. Check the url of the redfish.service, that the BMC is on, and that no firewall blocks the connection' apply rack.star
# castor names each BMC with a mistake, and not only the first one.
second_host='redfish.service(name = "bmc-2", url = "https://192.0.2.11", username = "castor", password = encrypted_secret(file = "secrets.json", names = ["bmc"]))'
tls=', certificate = "none.pem"' write_file 'https://192.0.2.10'
expect 1 'castor: cannot apply: rack.star:2:22: the BMC bmc-1: castor cannot use none.pem: there is no such file
castor: cannot apply: rack.star:5:16: the BMC bmc-2: it has no certificate. castor needs the certificate of a BMC, because it cannot check an IP address with the authorities of your computer yet. Save the certificate in a PEM file, and give its path as certificate' apply rack.star
second_host=

start On ''
write_file "http://127.0.0.1:$(< port)"
key_file=none expect 1 'castor: cannot apply: cannot read your key: you have no key. Make one with castor secrets keygen' apply rack.star
key_file=$folder/ben.key run secrets keygen ben 2> /dev/null
key_file=$folder/ben.key expect 1 'castor: cannot apply: cannot decrypt secrets.json: you are not one of its readers. Give the output of castor secrets public-key to a reader, who then runs castor secrets add-reader, or castor secrets replace-reader if you had another key' apply rack.star
stop
expect 1 'castor: cannot apply: the BMC bmc-1: castor could not connect to it. Check the url of the redfish.service, that the BMC is on, and that no firewall blocks the connection' apply rack.star
cat > other.star <<'STAR'
project(name = "shop")
region = aws.region(account = aws.account(name = "production", id = "111122223333"), name = "us-east-1")
aws.vpc(region = region, name = "web", cidr_block = "10.0.0.0/16")
STAR
[[ $(run apply other.star 2>&1) == *'castor does not call AWS yet'*'castor applied nothing'* ]] || exit 1
cat > read.star <<'STAR'
region = aws.region(account = aws.account(name = "production", id = "111122223333"), name = "us-east-1")
aws.data.vpc(region = region, tags = {"Name": "shared"})
STAR
# A dry run compares both providers, and shows what it read from AWS after the last request to the BMC.
"$fake_ec2" ec2_port &
ec2_server=$!
wait_for_port ec2_port
printf '[default]\naws_access_key_id = ASIAEXAMPLE\naws_secret_access_key = example\naws_session_token = example\n' > credentials
aws=(AWS_ENDPOINT_URL="http://127.0.0.1:$(< ec2_port)" AWS_SHARED_CREDENTIALS_FILE="$folder/credentials")
start On "$old"
cat >> rack.star <<'STAR'
region = aws.region(account = aws.account(name = "production", id = "111122223333"), name = "us-east-1")
shared = aws.data.vpc(region = region, tags = {"team": "network"})
aws.subnet(name = "web-a", vpc = shared, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
STAR
expect 0 'AWS › production 111122223333 › us-east-1

 ← aws.data.vpc  vpc-0123456789abcdef0  {"team": "network"}  rack.star:7

 + aws.subnet web-a  rack.star:8
     not checked: cidr_block, because castor does not read the other subnets of aws.data.vpc "vpc-0123456789abcdef0"

Redfish

 ~ redfish.virtual_media web-1  rack.star:4
     image  "'$old'" → "'$image'"

= 2 unchanged, ~ 1 to change, + 1 new
← 1 data source read, 1 check not done
4 requests to AWS' apply --dry-run rack.star
expect 1 'castor: cannot apply: castor cannot change redfish.service in a file that names an account of AWS yet. Put the resources of AWS into a file of their own, or give --dry-run to compare all of them' apply rack.star
output=$(run apply --dry-run --json rack.star)
[[ $output == *'"id":"vpc-0123456789abcdef0","owner":"111122223333","values":{"cidr_block":"10.0.0.0/16"}'*'"provider":"redfish"'*'"actual":"'$old'"'*'"data_sources":1,"unchecked":1,"requests":4,'* ]] || exit 1
expect_requests
# castor identity sends no password to the BMC.
: > requests
expect 0 'AWS
    first credentials
        source    AWS_SHARED_CREDENTIALS_FILE
        identity  arn:aws:sts::111122223333:assumed-role/castor/castor

    production 111122223333
        us-east-1  arn:aws:sts::111122223333:assumed-role/castor/castor

Redfish
    castor identity does not log in to a BMC. castor apply --dry-run does

1 of 1 region is ready' identity rack.star
[[ $(run identity --json rack.star) == *'{"type":"provider","provider":"redfish","status":"not_supported"}'* ]] || exit 1
[[ ! -s requests ]] || exit 1
aws=()
stop
reads_aws='the file reads resources of AWS, and only castor apply can do that yet. Put the resources of Redfish into a file of their own'
expect 1 "castor: cannot run: $reads_aws" run read.star web-1 boot_iso
usage=$(run help)
expect 2 $'castor: Unknown action: restart\n\n'"$usage" run rack.star web-1 restart
expect 2 $'castor: run needs the name of a host and an action, such as boot_iso\n\n'"$usage" run rack.star web-1
expect 2 $'castor: Unknown option: --force\n\n'"$usage" apply --force rack.star
expect 2 $'castor: Unknown option: --dry-run\n\n'"$usage" run --dry-run rack.star web-1 boot_iso
