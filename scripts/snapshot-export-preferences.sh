#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
MATRIX_OS="${1:-}"

case "${MATRIX_OS}" in
  macos-15 | macos-26 | xcode-27) ;;
  *)
    echo "Unsupported macOS snapshot target: ${MATRIX_OS}" >&2
    exit 2
    ;;
esac

readonly MATRIX_OS
readonly TARGET_PREFERENCES="${REPO_ROOT}/preferences/src/${MATRIX_OS}/VoiceOver"
readonly EXPORT_ARCHIVE="${HOME}/Documents/VoiceOver Archive.voprefs"

if [[ -e "${EXPORT_ARCHIVE}" || -L "${EXPORT_ARCHIVE}" ]]; then
  echo "VoiceOver export already exists at ${EXPORT_ARCHIVE}; refusing to replace it" >&2
  exit 1
fi

ARCHIVE_CREATED=0

cleanup() {
  local exit_code=$?

  trap - EXIT
  set +e

  if [[ "${ARCHIVE_CREATED}" -eq 1 ]] && ! rm -rf "${EXPORT_ARCHIVE}"; then
    echo "Failed to remove the temporary VoiceOver export" >&2
    exit_code=1
  fi

  exit "${exit_code}"
}

trap cleanup EXIT

open -a "VoiceOver Utility"
sleep 10

ARCHIVE_CREATED=1
osascript <<'APPLESCRIPT'
tell application "System Events"
  tell process "VoiceOver Utility"
    set frontmost to true
    keystroke "e" using {shift down, command down}
  end tell
end tell
APPLESCRIPT

sleep 10

osascript <<'APPLESCRIPT'
tell application "System Events"
  keystroke return
end tell
APPLESCRIPT

sleep 10

if [[ ! -e "${EXPORT_ARCHIVE}" ]]; then
  echo "VoiceOver preferences export was not created at ${EXPORT_ARCHIVE}" >&2
  exit 1
fi

mkdir -p "${TARGET_PREFERENCES}"
rsync -a \
  "${EXPORT_ARCHIVE}" \
  "${TARGET_PREFERENCES}/"
