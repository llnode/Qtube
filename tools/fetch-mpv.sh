#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
vendor_dir=entry/src/main/cpp/third_party/mpv
destination="$vendor_dir/libqtube_mpv.so"
revision=9316fac18d0797bb4b9159fdfef3dd5fa42e4e28
upstream="https://raw.githubusercontent.com/Ember5843/YourPipe/$revision/libmpv_napi/src/main/cpp/mpv-sdk/lib/arm64-v8a/libmpv.so.2"
expected_sha=6d2ebf1cf4e80df7b8afcaf47338e2efd5448a9a4aae254eb51bf856fcc7adee

if command -v sha256sum >/dev/null 2>&1; then
  set -- sha256sum
else
  set -- shasum -a 256
fi

if [ -f "$destination" ]; then
  installed_checksum=$("$@" "$destination")
  if [ "${installed_checksum%% *}" = "$expected_sha" ]; then
    printf '%s\n' "Verified $destination"
    exit 0
  fi
fi

temporary_file=$(mktemp "$vendor_dir/libqtube_mpv.XXXXXX")
trap 'rm -f "$temporary_file"' EXIT
trap 'exit 1' HUP INT TERM
curl --fail --silent --show-error --location --retry 2 "$upstream" --output "$temporary_file"
downloaded_checksum=$("$@" "$temporary_file")
if [ "${downloaded_checksum%% *}" != "$expected_sha" ]; then
  printf '%s\n' 'libmpv download failed SHA-256 verification.' >&2
  exit 1
fi

mv -f "$temporary_file" "$destination"
printf '%s\n' "Downloaded and verified $destination"
