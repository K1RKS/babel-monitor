#!/bin/sh
# POST a JSON file to babel-vault (cleartext HTTP). Args are never passed through a shell eval.
# Usage: push-post.sh <url> <token> <request.json> <response.body> <exit.code>
set -eu
URL=$1
TOKEN=$2
REQ=$3
RESP=$4
CODEF=$5
# uclient-fetch writes body to -O; exit status to CODEF
set +e
# AREDN uclient-fetch wants --header=, not -H
uclient-fetch -q -T 8 -O "$RESP" \
	--post-file="$REQ" \
	--header="Content-Type: application/json" \
	--header="Authorization: Bearer ${TOKEN}" \
	"$URL"
rc=$?
set -e
printf '%s\n' "$rc" > "$CODEF"
exit 0
