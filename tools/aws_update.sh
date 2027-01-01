#!/usr/bin/env bash
#
# aws_update.sh: get the newest models of AWS, write the types of src/aws again, and print what changed as Markdown.
# It prints nothing when castor is up to date. It changes types.zig and outputs.zig of each service, and never
# src/aws/region.zig: a person adds a region there, because the last zone of a region is not in partitions.json.
#
# Usage: tools/aws_update.sh

set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."

# The folders of the services in https://github.com/aws/api-models-aws.
readonly folders=(models/auto-scaling models/ec2 models/elastic-load-balancing-v2 models/iam models/sts)
readonly partitions="https://raw.githubusercontent.com/aws/aws-sdk-go-v2/main/internal/endpoints/awsrulesfn/partitions.json"

work="$(mktemp -d)"
readonly work
trap 'rm -rf "$work"' EXIT

git clone --quiet --depth 1 --filter blob:none --sparse https://github.com/aws/api-models-aws "$work/models"
git -C "$work/models" sparse-checkout set "${folders[@]}"
zig build aws-types -- "$work/models/models"
zig fmt src/aws > /dev/null
# Without this line, `git diff` leaves out the types of a new service.
git add --intent-to-add src/aws/*/{types,outputs}.zig
git diff HEAD -- src/aws/*/{types,outputs}.zig > "$work/types.diff"

curl --fail --silent --show-error --location --retry 3 --output "$work/partitions.json" "$partitions"
# A name such as `aws-global` stands for a service with no region.
jq --raw-output '.partitions[] | .id as $partition | .outputs.dnsSuffix as $suffix | .regions | keys[]
  | select(endswith("-global") | not) | "\(.) \($partition) \($suffix)"' "$work/partitions.json" | sort > "$work/aws"
zig build aws-regions | sort > "$work/castor"
# diff exits with 1 when the files differ.
(cd "$work" && diff -U0 --label castor --label aws castor aws > regions.diff) || [[ $? -eq 1 ]]

if [[ -s "$work/regions.diff" ]]; then
  echo "The regions of \`src/aws/region.zig\` differ from those of the [AWS SDK for Go]($partitions):"
  printf '\n```diff\n%s\n```\n\n' "$(cat "$work/regions.diff")"
fi
if [[ -s "$work/types.diff" ]]; then
  echo "The types of \`src/aws\` differ from the models of [aws/api-models-aws](https://github.com/aws/api-models-aws) at commit \`$(git -C "$work/models" rev-parse --short HEAD)\`:"
  printf '\n```diff\n%s\n```\n' "$(cat "$work/types.diff")"
fi
