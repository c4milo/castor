#!/bin/bash
# Runs `castor` as a person does, and compares what it prints and its exit status.
# Usage: command_test.sh <castor>
set -euo pipefail

castor=$(realpath "$1")
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
cd "$folder"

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
expect_usage 'castor: build needs a folder to write the images into' build app/image.star
expect_usage 'castor: Unexpected argument: more' build app/image.star out more

expect 1 'castor: app/empty.star declares no image. Declare one with oci_image' build app/empty.star out
expect 0 '0 resources' show app/empty.star

refused=$("$castor" build app/image.star out 2>&1) && exit 1
[[ $refused == *'oci_image: for parameter files: app/server: it is not executable. Run chmod +x on it'* ]]
[[ ! -e out ]]

chmod +x app/server
digest=sha256:95764f200d09ebccb57fd0a15492acf4f5a2c166879acd0863c26d18effbe71b
expect 0 "$digest  out/web" build app/image.star out
[[ -f out/web/blobs/sha256/${digest#sha256:} ]]
[[ $("$castor" show app/image.star) == *"digest = \"$digest\""*$'\n1 image' ]]

mkdir site site/web
echo mine > site/web/notes
expect 1 'castor: cannot write site/web: the folder has files that castor did not write. Choose another folder, or empty this one' build app/image.star site

ln -s empty.star app/link.star
# The person names this file, so it can be a link.
expect 0 '0 resources' show app/link.star

mkdir other
rm -r out/web
ln -s ../other out/web
expect 1 'castor: cannot write out/web: a part of the path is a file or a symbolic link, and not a folder' build app/image.star out
[[ -z $(ls other) ]]
