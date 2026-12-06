#!/bin/sh
# GET an APK from babel-vault (cleartext HTTP) with Bearer token.
# Usage: fetch-apk.sh <url> <token> <output.apk> <exit.code>
set -eu
URL=$1
TOKEN=$2
OUT=$3
CODEF=$4
set +e
# AREDN uclient-fetch wants --header=, not -H
uclient-fetch -q -T 60 -O "$OUT" \
	--header="Authorization: Bearer ${TOKEN}" \
	"$URL"
rc=$?
set -e
printf '%s\n' "$rc" > "$CODEF"
exit 0
