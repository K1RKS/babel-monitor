#!/bin/sh
# POST a JSON file to babel-vault (cleartext HTTP). Args are never passed through a shell eval.
# Usage: push-post.sh <url> <token> <request.body> <response.body> <exit.code> [encoding] [fetch_timeout_s]
# encoding: identity (default) or gzip — when gzip, sends Content-Encoding: gzip
set -eu
URL=$1
TOKEN=$2
REQ=$3
RESP=$4
CODEF=$5
ENC=${6:-identity}
TMO=${7:-8}
set +e
# AREDN uclient-fetch wants --header=, not -H
if [ "$ENC" = "gzip" ]; then
	uclient-fetch -q -T "$TMO" -O "$RESP" \
		--post-file="$REQ" \
		--header="Content-Type: application/json" \
		--header="Content-Encoding: gzip" \
		--header="Authorization: Bearer ${TOKEN}" \
		"$URL"
else
	uclient-fetch -q -T "$TMO" -O "$RESP" \
		--post-file="$REQ" \
		--header="Content-Type: application/json" \
		--header="Authorization: Bearer ${TOKEN}" \
		"$URL"
fi
rc=$?
set -e
printf '%s\n' "$rc" > "$CODEF"
exit 0
