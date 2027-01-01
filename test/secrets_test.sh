#!/bin/bash
# Runs `castor secrets` as a person does, with a home folder of its own, and gives the files to `encrypted_secret`.
# Usage: secrets_test.sh <castor> <terminal>
# bash 3.2 of macOS does not stop at a `[[ ]]` that fails, so each one has `|| exit 1`.
set -euo pipefail

castor=$(realpath "$1")
terminal=$(realpath "$2")
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
trap 'echo "secrets_test.sh: line $LINENO failed" >&2' ERR
cd "$folder"
# Without this, castor warns about each key file of this test.
umask 077
mkdir temporary

# run <arguments of castor>... The keys of the person who runs the test stay out of it.
run() {
  env -i PATH="$PATH" HOME="$folder" TMPDIR="$folder/temporary" CASTOR_SECRETS_KEY_FILE="${key_file:-$folder/keys/secrets.key}" \
    EDITOR="${editor:-}" "$castor" "$@"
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
}

# expect_usage <first line> <arguments of castor>...
expect_usage() {
  local first=$1
  shift
  expect 2 "$first"$'\n\n'"$usage" "$@"
}

usage=$(run secrets help)
expect_usage 'castor: secrets needs a command' secrets
expect_usage 'castor: Unknown command: secrets show' secrets show
expect_usage 'castor: Unexpected argument: more' secrets keygen ana more
expect_usage 'castor: edit needs a file' secrets edit
expect_usage 'castor: Unknown option: --force' secrets edit --force
expect_usage 'castor: Unexpected argument: more' secrets edit a.json more
expect_usage 'castor: set needs the names that lead to the value' secrets set a.json
expect_usage 'castor: a name is empty, or it is not UTF-8' secrets set a.json bank ''
expect_usage 'castor: a name is empty, or it is not UTF-8' secrets set a.json $'caf\351'
expect_usage 'castor: keygen needs your name, such as ana' secrets keygen
expect_usage 'castor: keygen cannot use this name. A name has 64 characters at most. They are letters, digits and . _ - @, and the first one is no -' secrets keygen 'ana b'
expect_usage 'castor: Unexpected argument: more' secrets public-key more
expect_usage 'castor: add-reader needs the file of a public key' secrets add-reader a.json
expect_usage 'castor: Unexpected argument: more' secrets add-reader a.json ana.pub more
expect_usage 'castor: remove-reader needs the name of a reader' secrets remove-reader a.json
expect_usage 'castor: Unexpected argument: more' secrets keygen --rotate more

expect_usage 'castor: an argument has a private key in it. Put the key into CASTOR_SECRETS_KEY' secrets public-key CASTOR-SECRETS-PRIVATE-KEY-x

no_key='you have no key. Make one with castor secrets keygen'
expect 1 "castor: cannot read $folder/keys/secrets.key: $no_key" secrets set a.json name <<< value
expect 1 "castor: cannot change $folder/keys/secrets.key: $no_key" secrets keygen --rotate

# The first run makes the key, and the second one changes nothing. No output has the key.
expect 0 "castor: made a private key for ana in $folder/keys/secrets.key. Keep a copy, because castor cannot make the same key again" secrets keygen ana
cp keys/secrets.key first.key
expect 0 "castor: you have a key already, for ana in $folder/keys/secrets.key" secrets keygen ana
cmp keys/secrets.key first.key
[[ $(grep -c '^CASTOR-SECRETS-PRIVATE-KEY-' keys/secrets.key) == 1 ]] || exit 1
[[ $(ls -ld keys | cut -c1-10) == drwx------ && $(ls -l keys/secrets.key | cut -c1-10) == -rw------- ]] || exit 1

expect 0 'castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< hunter2
expect 0 'castor: encrypted the value of payment.other in secrets.json' secrets set secrets.json payment other <<< correct-horse
[[ $(grep -c '": "cose:' secrets.json) == 2 ]] || exit 1
if grep -q 'hunter2\|correct-horse' secrets.json; then exit 1; fi
expect 1 'castor: cannot write a value at payment: other names are below it. Add the names that lead to one value' secrets set secrets.json payment <<< value
expect 1 'castor: cannot write a value at payment.key.more: a name on the way has a value, so no name can be below it' secrets set secrets.json payment key more <<< value
expect 1 'castor: the value is empty' secrets set secrets.json payment key < /dev/null
expect 1 'castor: the value is not UTF-8' secrets set secrets.json payment key <<< $'\377'
expect 1 'castor: cannot write none/a.json: its folder does not exist' secrets set none/a.json name <<< value

# The editor gets the decrypted file, and castor deletes it in each case. A value that did not change keeps its text.
cp secrets.json before.json
expect 1 'castor: cannot edit secrets.json: set EDITOR to a program that changes the file. Or use castor secrets set, which needs no editor' secrets edit secrets.json < /dev/null
cat > change.sh <<'EDIT'
sed 's/hunter2/hunter3/' "$1" > "$1.new"
cp "$1" "$SAVED"
mv "$1.new" "$1"
EDIT
editor="SAVED='$folder/decrypted.json' bash '$folder/change.sh'" expect 0 'castor: encrypted your change in secrets.json' secrets edit secrets.json
[[ $(< decrypted.json) == *'"key": "hunter2"'*'"other": "correct-horse"'* ]] || exit 1
[[ $(grep '"other"' secrets.json) == "$(grep '"other"' before.json)" && $(grep '"key"' secrets.json) != "$(grep '"key"' before.json)" ]] || exit 1
# The editor does not get the private key.
env -i PATH="$PATH" TMPDIR="$folder/temporary" CASTOR_SECRETS_KEY="$(grep '^CASTOR' first.key)" EDITOR='env > seen; true' "$castor" secrets edit secrets.json 2> /dev/null
grep -q '^TMPDIR=' seen
if grep -q 'CASTOR' seen; then exit 1; fi
editor=true expect 0 'castor: you changed nothing, so castor did not write secrets.json. If your editor is still open, set EDITOR to a command that waits, such as "code --wait"' secrets edit secrets.json
editor=true expect 0 'castor: you wrote no value, so castor did not make new.json' secrets edit new.json
[[ ! -e new.json ]] || exit 1
editor=false expect 1 'castor: cannot edit secrets.json: the editor failed. Set EDITOR to another one' secrets edit secrets.json
echo 'printf "{\"key\": hunter4}" > "$1"' > change.sh
# The message does not have the text, because it is a secret.
editor="bash '$folder/change.sh'" expect 1 'castor: cannot encrypt the text: it is not one correct JSON object, at line 1, column 9' secrets edit secrets.json < /dev/null
echo 'printf "{\"key\": 5432}" > "$1"' > change.sh
editor="bash '$folder/change.sh'" expect 1 'castor: cannot encrypt the text: a value is not a string. Write a number or a boolean as a string' secrets edit secrets.json < /dev/null
# Another program can write the file while the editor is open.
cat > change.sh <<'EDIT'
echo '{}' > "$1"
cp "$OTHER" "$FILE"
EDIT
cp secrets.json kept.json
editor="OTHER='$folder/before.json' FILE='$folder/secrets.json' bash '$folder/change.sh'" \
  expect 1 'castor: cannot write secrets.json: another program changed it at the same time. castor did not write your change'$'\n''castor: copy your change out of the editor. Then quit, and run castor secrets edit again' secrets edit secrets.json < /dev/null
cp kept.json secrets.json
[[ -z $(ls -A temporary) ]] || exit 1

# A person who is no reader can neither read the file nor add a value to it. A reader adds them with their public key.
as_ben() { key_file=$folder/ben.key "$@"; }
not_reader='castor: cannot decrypt secrets.json: you are not one of its readers. Give the output of castor secrets public-key to a reader, who then runs castor secrets add-reader, or castor secrets replace-reader if you had another key'
as_ben run secrets keygen ben 2> /dev/null
as_ben run secrets public-key > ben.pub
[[ $(grep -c '^CASTOR-SECRETS-PUBLIC-KEY-.* ben$' ben.pub) == 1 && $(wc -l < ben.pub) -eq 1 ]] || exit 1
as_ben expect 1 "$not_reader" secrets set secrets.json payment key <<< value
as_ben expect 1 "$not_reader" secrets add-reader secrets.json ben.pub
cp secrets.json before.json
expect 0 'castor: ben can now read secrets.json' secrets add-reader secrets.json ben.pub
[[ $(grep 'cose:' secrets.json) == "$(grep 'cose:' before.json)" ]] || exit 1
as_ben expect 0 'castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< value
expect 0 'castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< value
expect 1 'castor: cannot change secrets.json: ben has this public key already' secrets add-reader secrets.json ben.pub
sed 's/ ben$/ carla/' ben.pub > same.pub
expect 1 'castor: cannot change secrets.json: ben has this public key already' secrets add-reader secrets.json same.pub
expect 1 'castor: cannot read none.json: there is no such file' secrets add-reader none.json ben.pub

# The files that have no public key. No message has the text of a private key.
expect 1 'castor: cannot use ben.key: it has a private key, which only its owner can have. Ask the owner for the output of castor secrets public-key' secrets add-reader secrets.json ben.key
not_public='it is not one public key. A public key starts with CASTOR-SECRETS-PUBLIC-KEY-'
expect 1 "castor: cannot use secrets.json: $not_public" secrets add-reader secrets.json secrets.json
cat ben.pub same.pub > two.pub
expect 1 "castor: cannot use two.pub: $not_public" secrets add-reader secrets.json two.pub
cut -d' ' -f1 ben.pub > unnamed.pub
expect 1 'castor: cannot use unnamed.pub: a key needs a space and the name of its owner after it. A name has 64 characters at most. They are letters, digits and . _ - @, and the first one is no -' secrets add-reader secrets.json unnamed.pub
# The last 32 bytes, which are the key of X25519, are zeros.
public_key=$(< unnamed.pub)
zeros=$(printf 'A%.0s' {1..44})
no_private_key='no private key belongs to this public key. Ask its owner for the output of castor secrets public-key'
echo "${public_key%"${public_key: -44}"}$zeros zed" > zeros.pub
expect 1 "castor: cannot use zeros.pub: $no_private_key" secrets add-reader secrets.json zeros.pub
sed 's/ zed$/ ben/' zeros.pub > zeros-ben.pub
expect 1 "castor: cannot use zeros-ben.pub: $no_private_key" secrets replace-reader secrets.json zeros-ben.pub
expect 1 'castor: cannot read none.pub: there is no such file' secrets add-reader secrets.json none.pub

# A person changes their key. The old key still decrypts until the new one is in the file, and then it does not.
cp keys/secrets.key old.key
expect 0 "castor: put a new private key before the old one in $folder/keys/secrets.key. Write your new public key into a file with castor secrets public-key. Then run castor secrets replace-reader with it for each of your encrypted files, and delete the old key" secrets keygen --rotate
[[ $(grep -c '^CASTOR-SECRETS-PRIVATE-KEY-.* ana$' keys/secrets.key) == 2 && $(tail -2 keys/secrets.key) == "$(< first.key)" && $(ls -l keys/secrets.key | cut -c1-10) == -rw------- ]] || exit 1
run secrets public-key > ana.pub
expect 1 'castor: cannot change secrets.json: ana is a reader already, with another public key. If it is the same person with a new key, use castor secrets replace-reader. If it is another person, they need a key with another name' secrets add-reader secrets.json ana.pub
cp secrets.json before.json
# Nobody takes the place of another reader with a key that is in the file, or of a reader who does not exist.
sed 's/ ben$/ ana/' ben.pub > same.pub
as_ben expect 1 'castor: cannot change secrets.json: ben has this public key already' secrets replace-reader secrets.json same.pub
sed 's/ ana$/ carla/' ana.pub > carla.pub
expect 1 'castor: cannot change secrets.json: carla is no reader of it' secrets replace-reader secrets.json carla.pub
cmp secrets.json before.json
# A file can come from Windows.
sed $'s/$/\r/' ana.pub > windows.pub
mv windows.pub ana.pub
expect 0 'castor: ana has a new public key in secrets.json. The old private key still opens the versions in git, so change the secrets if another person may have it' secrets replace-reader secrets.json ana.pub
if [[ $(grep '"other"' secrets.json) == "$(grep '"other"' before.json)" ]]; then exit 1; fi
key_file=$folder/old.key expect 1 "$not_reader" secrets set secrets.json payment key <<< value
as_ben expect 0 'castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< value
head -2 keys/secrets.key | sed $'s/$/\r/' > new.key
# A new file is for the new key.
run secrets set new.json a <<< value 2> /dev/null
key_file=$folder/new.key run secrets set new.json a <<< value 2> /dev/null
rm new.json
key_file=$folder/new.key expect 0 'castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< value

# castor encrypts each value again when a reader leaves. Nobody can take their own access away.
cp secrets.json before.json
expect 1 'castor: cannot change secrets.json: carla is no reader of it' secrets remove-reader secrets.json carla
expect 1 'castor: cannot write secrets.json: you could not read it afterwards. Another reader must make this change' secrets remove-reader secrets.json ana
cmp secrets.json before.json
expect 0 'castor: ben cannot read secrets.json any more, but can still read the old versions in git. Change the secrets too' secrets remove-reader secrets.json ben
if [[ $(grep '"other"' secrets.json) == "$(grep '"other"' before.json)" ]]; then exit 1; fi
as_ben expect 1 "$not_reader" secrets set secrets.json payment key <<< value
expect 1 'castor: cannot write secrets.json: you could not read it afterwards. Another reader must make this change' secrets remove-reader secrets.json ana

# A person without a private key of the file changes the name of a reader.
sed 's/"ben": {/"eve": {/' before.json > changed.json
expect 1 'castor: cannot decrypt changed.json at readers.eve: a person who cannot read the file added or changed this reader. Restore the file from git' secrets remove-reader changed.json ben

# The key can be in a variable, and in the default folder. A symbolic link stays one.
key=$(grep '^CASTOR-SECRETS-PRIVATE-KEY-' new.key | tr -d '\r')
# Without its line breaks, the whole text is a comment.
if env -i PATH="$PATH" CASTOR_SECRETS_KEY="# Made on 2026-12-31 $key" "$castor" secrets public-key 2> errors; then exit 1; fi
[[ $(< errors) == 'castor: cannot read CASTOR_SECRETS_KEY: it has no key. Copy the whole key file into it, with its line breaks' ]] || exit 1
ln -s secrets.json link.json
env -i PATH="$PATH" CASTOR_SECRETS_KEY="$key" "$castor" secrets set link.json payment key <<< hunter5 2> /dev/null
[[ -L link.json ]] || exit 1
if env -i PATH="$PATH" CASTOR_SECRETS_KEY="$key" "$castor" secrets keygen ana 2> errors; then exit 1; fi
[[ $(< errors) == 'castor: CASTOR_SECRETS_KEY has your key, and castor would not read a file with a new one. Unset the variable first' ]] || exit 1
env -i PATH="$PATH" XDG_CONFIG_HOME="$folder/config" "$castor" secrets keygen ana 2> /dev/null
env -i PATH="$PATH" HOME="$folder" "$castor" secrets keygen ana 2> /dev/null
[[ -s config/castor/secrets.key && -s .config/castor/secrets.key ]] || exit 1
# A message does not have the line, because it can be a key with a mistake.
echo "x$key" > wrong.key
key_file=$folder/wrong.key expect 1 "castor: cannot read $folder/wrong.key: it has a line that is no private key and no comment. A private key starts with CASTOR-SECRETS-PRIVATE-KEY-" secrets set secrets.json a <<< value

# castor refuses a value that somebody moved to another name without the key.
sed 's/"payment"/"billing"/' secrets.json > changed.json
expect 1 'castor: cannot decrypt changed.json at billing.key: a person who cannot read the file changed or moved this value. Restore it from git, or delete it from the file and set it again' secrets set changed.json a <<< value

# castor shows a file with secrets without a key. It refuses each name that does not lead to an encrypted string.
declare_secret() {
  echo 'project(name = "shop")'
  echo 'virginia = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")'
  echo "aws.secrets_manager_secret(name = \"payment\", region = virginia, secret_string = encrypted_secret(file = \"$1\", names = [$2]))"
}
expect_mistake() {
  declare_secret "$2" "$3" > a.star
  local output
  if output=$(key_file=/none run show --json a.star 2> /dev/null); then exit 1; fi
  if [[ $output != *"\"message\":\"encrypted_secret: for parameter $1\""* ]]; then
    printf 'expected: %s\ngot: %s\n' "$1" "$output" >&2
    exit 1
  fi
}
declare_secret secrets.json '"payment", "key"' > a.star
[[ $(key_file=/none run show a.star) == *'encrypted_secret(file = "secrets.json", names = ["payment", "key"])'*'1 resource' ]] || exit 1
expect_mistake 'names: secrets.json has no value at payment.none' secrets.json '"payment", "none"'
expect_mistake 'names: secrets.json has more names below payment. Add the names that lead to one value' secrets.json '"payment"'
expect_mistake 'file: none.json: there is no such file' none.json '"a"'
echo '{"a": "hunter2"}' > plain.json
expect_mistake 'file: plain.json: it is no file of castor secrets. Such a file has the two members readers and secrets' plain.json '"a"'
expect 1 'castor: cannot read plain.json: it is no file of castor secrets. Such a file has the two members readers and secrets' secrets set plain.json b <<< value
echo '{"readers": {}, "secrets": {"a": "hunter2"}}' > plain.json
expect_mistake 'file: plain.json: a value in it is not encrypted' plain.json '"a"'
echo '{"readers": {}, "secrets": {}}' > plain.json
expect_mistake 'file: plain.json: it has no reader' plain.json '"a"'
echo '{"readers": {"ana": {}}, "secrets": {}}' > plain.json
expect_mistake 'file: plain.json: a reader in it is not correct. Restore the file from git' plain.json '"a"'
echo '{"a": hunter2}' > plain.json
expect_mistake 'file: plain.json: it is not one correct JSON object' plain.json '"a"'
head -c 1048577 /dev/zero > plain.json
expect_mistake 'file: plain.json: it has more than 1048576 bytes' plain.json '"a"'

# An object without a value has no tag, so anybody could add its name.
echo '{"readers": {}, "secrets": {"a": {}}}' > plain.json
expect_mistake 'file: plain.json: a name has no value below it. Delete the name' plain.json '"a"'

# A file without a key, one that others can read, one that is full, and a link to nothing.
echo '# nothing' > empty.key
for command in 'keygen ana' 'keygen --rotate'; do
  # shellcheck disable=SC2086
  key_file=$folder/empty.key run secrets $command 2> errors && exit 1
  [[ $(< errors) == *'/empty.key: it has no key. Delete it, and make a key with castor secrets keygen' ]] || exit 1
done
chmod 644 new.key
key_file=$folder/new.key expect 0 "castor: warning: other people on this computer can use $folder/new.key. Run chmod 600 on it"$'\n''castor: encrypted the value of payment.key in secrets.json' secrets set secrets.json payment key <<< value
{ cat first.key; printf '#%.0s' {1..65450}; } > full.key
cp full.key before.key
key_file=$folder/full.key expect 1 "castor: cannot change $folder/full.key: it has more than 65536 bytes. Delete the keys that no file needs" secrets keygen --rotate
cmp full.key before.key
ln -s none.json broken.json
expect 1 'castor: cannot write broken.json: another program made it at the same time, or it is a symbolic link to a file that does not exist. castor wrote nothing' secrets set broken.json a <<< value

# Runs at the same time lose no key, and lose no value without an error.
cp first.key many.key
for _ in {1..8}; do key_file=$folder/many.key run secrets keygen --rotate 2> /dev/null & done
wait
[[ $(grep -c '^CASTOR-SECRETS-PRIVATE-KEY-' many.key) == 9 ]] || { echo 'a rotation lost a key' >&2; exit 1; }
run secrets set many.json first <<< value 2> /dev/null
for index in {1..8}; do { run secrets set many.json "name-$index" <<< value 2> /dev/null && echo "$index" >> written; } & done
wait
[[ $(grep -c '"name-' many.json) == "$(grep -c . written)" ]] || { echo 'castor lost a value' >&2; exit 1; }

# A terminal. castor shows nothing that the person types, also when it comes at once, and stores no part of a longer text.
type_value() { env -i PATH="$PATH" CASTOR_SECRETS_KEY_FILE="$folder/keys/secrets.key" "$terminal" "$1" "$castor" secrets set typed.json a 2>&1; }
for _ in {1..10}; do
  output=$(type_value 'hunter2\n')
  [[ $output == 'Value of a (one line, 1000 bytes at most): '* && $output != *hunter2* ]] || { echo "$output" >&2; exit 1; }
done
cp typed.json before.json
for text in 'hunter2\nhunter3' 'hunter2\nhunter3\n' 'hunter2\nhunter3\nhunter4'; do
  if output=$(type_value "$text"); then echo 'castor stored a part of the text' >&2; exit 1; fi
  [[ $output == *'the standard input: it has more than one line'* && $output != *hunter* ]] || { echo "$output" >&2; exit 1; }
done
if output=$(type_value "$(printf 'a%.0s' {1..1001})\\n"); then exit 1; fi
[[ $output == *'the standard input: it has more than 1000 bytes'* ]] || { echo "$output" >&2; exit 1; }
cmp typed.json before.json

# A key in place of the path. No message has it, and no file has it as its name.
for command in 'keygen ana' 'keygen --rotate' 'set typed.json a'; do
  # shellcheck disable=SC2086
  output=$(key_file=$key run secrets $command 2>&1 <<< value) && exit 1
  [[ $output == *'CASTOR_SECRETS_KEY_FILE has a key and not a path. Put the key into CASTOR_SECRETS_KEY' && $output != *"$key"* && ! -e $key ]] || { echo "$output" >&2; exit 1; }
done
