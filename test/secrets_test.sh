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
expect_usage 'castor: Unexpected argument: more' secrets keygen more
expect_usage 'castor: edit needs a file' secrets edit
expect_usage 'castor: Unknown option: --force' secrets edit --force
expect_usage 'castor: Unexpected argument: more' secrets edit a.json more
expect_usage 'castor: set needs the names that lead to the value' secrets set a.json
expect_usage 'castor: a name is empty, or it is not UTF-8' secrets set a.json bank ''
expect_usage 'castor: a name is empty, or it is not UTF-8' secrets set a.json $'caf\351'
expect_usage 'castor: Unexpected argument: more' secrets reencrypt a.json more
expect_usage 'castor: Unexpected argument: more' secrets keygen --rotate more

no_key='you have no key. To get the one of your team, ask a person who has it. To make a new one, run castor secrets keygen'
expect 1 "castor: cannot use a.json: $no_key" secrets set a.json name <<< value
expect 1 "castor: cannot change $folder/keys/secrets.key: $no_key" secrets keygen --rotate

# The first run makes the key, and the second one changes nothing. No output has the key.
expect 0 "castor: made your key in $folder/keys/secrets.key. Keep a copy in a password manager. Without it, nobody can decrypt your files" secrets keygen
cp keys/secrets.key first.key
expect 0 "castor: you have a key already, in $folder/keys/secrets.key" secrets keygen
cmp keys/secrets.key first.key
[[ $(grep -c '^CASTOR-SECRETS-KEY-' keys/secrets.key) == 1 ]] || exit 1
[[ $(ls -ld keys | cut -c1-10) == drwx------ && $(ls -l keys/secrets.key | cut -c1-10) == -rw------- ]] || exit 1

expect 0 '' secrets set secrets.json payment key <<< hunter2
expect 0 '' secrets set secrets.json payment other <<< correct-horse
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
editor="SAVED='$folder/decrypted.json' bash '$folder/change.sh'" expect 0 '' secrets edit secrets.json
[[ $(< decrypted.json) == *'"key": "hunter2"'*'"other": "correct-horse"'* ]] || exit 1
[[ $(grep '"other"' secrets.json) == "$(grep '"other"' before.json)" && $(grep '"key"' secrets.json) != "$(grep '"key"' before.json)" ]] || exit 1
editor=true expect 0 'castor: secrets.json did not change. If your editor is still open, set EDITOR to a command that waits, such as "code --wait"' secrets edit secrets.json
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

# A person with another key can neither read the file nor add a value to it.
key_file=$folder/other.key run secrets keygen 2> /dev/null
other='castor: cannot decrypt secrets.json at payment.key: this value has another key than yours. Ask a person who can read it for the key'
key_file=$folder/other.key expect 1 "$other" secrets set secrets.json payment key <<< value

# After a new key, the old one still decrypts. castor encrypts with the new one, and then the old one decrypts no more.
expect 0 "castor: put a new key before the old one in $folder/keys/secrets.key. Give the new key to your team first. Then run castor secrets reencrypt for each of your files, and delete the old key" secrets keygen --rotate
[[ $(grep -c '^CASTOR-SECRETS-KEY-' keys/secrets.key) == 2 && $(tail -2 keys/secrets.key) == "$(< first.key)" && $(ls -l keys/secrets.key | cut -c1-10) == -rw------- ]] || exit 1
cp secrets.json before.json
expect 0 '' secrets reencrypt secrets.json
if [[ $(grep '"other"' secrets.json) == "$(grep '"other"' before.json)" ]]; then exit 1; fi
key_file=$folder/first.key expect 1 "$other" secrets set secrets.json payment key <<< value
head -2 keys/secrets.key > new.key
key_file=$folder/new.key expect 0 '' secrets set secrets.json payment key <<< value
expect 1 'castor: cannot read none.json: there is no such file' secrets reencrypt none.json

# The key can be in a variable, and in the default folder. A symbolic link stays one.
key=$(grep '^CASTOR-SECRETS-KEY-' new.key)
ln -s secrets.json link.json
env -i PATH="$PATH" CASTOR_SECRETS_KEY="$key" "$castor" secrets set link.json payment key <<< hunter5
[[ -L link.json ]] || exit 1
if env -i PATH="$PATH" CASTOR_SECRETS_KEY="$key" "$castor" secrets keygen 2> errors; then exit 1; fi
[[ $(< errors) == 'castor: CASTOR_SECRETS_KEY has your key, and castor would not read a file with a new one. Unset the variable first' ]] || exit 1
env -i PATH="$PATH" XDG_CONFIG_HOME="$folder/config" "$castor" secrets keygen 2> /dev/null
env -i PATH="$PATH" HOME="$folder" "$castor" secrets keygen 2> /dev/null
[[ -s config/castor/secrets.key && -s .config/castor/secrets.key ]] || exit 1
# A message does not have the line, because it can be a key with a mistake.
echo "${key}x" > wrong.key
key_file=$folder/wrong.key expect 1 "castor: cannot read $folder/wrong.key: it has a line that is no key and no comment. A key starts with CASTOR-SECRETS-KEY-" secrets set secrets.json a <<< value

# castor refuses a value that somebody moved to another name without the key.
sed 's/"payment"/"billing"/' secrets.json > changed.json
expect 1 'castor: cannot decrypt changed.json at billing.key: somebody changed or moved this value without the key. Restore it from git, or delete it from the file and set it again' secrets set changed.json a <<< value

# castor shows a file with secrets without a key. It refuses each name that does not lead to an encrypted string.
declare_secret() {
  echo 'virginia = aws_region(account = aws_account(name = "production", id = "222222222222"), name = "us-east-1")'
  echo "aws_secrets_manager_secret(name = \"payment\", region = virginia, secret_string = encrypted_secret(file = \"$1\", names = [$2]))"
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
expect_mistake 'file: plain.json: a value in it is not encrypted' plain.json '"a"'
echo '{"a": hunter2}' > plain.json
expect_mistake 'file: plain.json: it is not one correct JSON object' plain.json '"a"'
head -c 1048577 /dev/zero > plain.json
expect_mistake 'file: plain.json: it has more than 1048576 bytes' plain.json '"a"'

# An object without a value has no tag, so anybody could add its name.
echo '{"a": {}}' > plain.json
expect_mistake 'file: plain.json: a name has no value below it. Delete the name' plain.json '"a"'

# A file without a key, one that others can read, one that is full, and a link to nothing.
echo '# nothing' > empty.key
for command in 'keygen' 'keygen --rotate'; do
  # shellcheck disable=SC2086
  key_file=$folder/empty.key run secrets $command 2> errors && exit 1
  [[ $(< errors) == *'/empty.key: it has no key. Write the key of your team into it. Or delete it, and make a new key with castor secrets keygen' ]] || exit 1
done
chmod 644 new.key
key_file=$folder/new.key expect 0 "castor: warning: other people on this computer can use $folder/new.key. Run chmod 600 on it" secrets set secrets.json payment key <<< value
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
[[ $(grep -c '^CASTOR-SECRETS-KEY-' many.key) == 9 ]] || { echo 'a rotation lost a key' >&2; exit 1; }
run secrets set many.json first <<< value
for index in {1..8}; do { run secrets set many.json "name-$index" <<< value 2> /dev/null && echo "$index" >> written; } & done
wait
[[ $(grep -c '"name-' many.json) == "$(grep -c . written)" ]] || { echo 'castor lost a value' >&2; exit 1; }

# A terminal. castor shows nothing that the person types, also when it comes at once, and stores no part of a longer text.
type_value() { env -i PATH="$PATH" CASTOR_SECRETS_KEY_FILE="$folder/keys/secrets.key" "$terminal" "$1" "$castor" secrets set typed.json a 2>&1; }
for _ in {1..10}; do
  output=$(type_value 'hunter2\n')
  [[ $output == 'Value (one line, 1000 bytes at most): '* && $output != *hunter2* ]] || { echo "$output" >&2; exit 1; }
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
for command in 'keygen' 'keygen --rotate' 'set typed.json a'; do
  # shellcheck disable=SC2086
  output=$(key_file=$key run secrets $command 2>&1 <<< value) && exit 1
  [[ $output == *'CASTOR_SECRETS_KEY_FILE has a key and not a path. Put the key into CASTOR_SECRETS_KEY' && $output != *"$key"* && ! -e $key ]] || { echo "$output" >&2; exit 1; }
done
