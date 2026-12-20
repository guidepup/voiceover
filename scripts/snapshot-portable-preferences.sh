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
readonly TEMP_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"

WORK_DIR="$(mktemp -d "${TEMP_ROOT%/}/guidepup-snapshot.XXXXXX")"
DMG_PATH="${WORK_DIR}/VoiceOverPreferences.dmg"
MOUNT_POINT="${WORK_DIR}/mount"
VOLUME_ATTACHED=0

cleanup() {
  local exit_code=$?

  trap - EXIT
  set +e

  if [[ "${VOLUME_ATTACHED}" -eq 1 ]] && ! hdiutil detach "${MOUNT_POINT}"; then
    echo "Failed to detach the VoiceOver preferences volume" >&2
    exit_code=1
  fi

  if ! rm -rf "${WORK_DIR}"; then
    echo "Failed to remove temporary snapshot files" >&2
    exit_code=1
  fi

  exit "${exit_code}"
}

trap cleanup EXIT

mkdir -p "${MOUNT_POINT}"
hdiutil create \
  -size 256m \
  -fs APFS \
  -volname VoiceOverPreferences \
  -ov \
  "${DMG_PATH}"

hdiutil attach "${DMG_PATH}" -mountpoint "${MOUNT_POINT}"
VOLUME_ATTACHED=1

/usr/bin/osascript "${SCRIPT_DIR}/start-portable-preferences.applescript"

mkdir -p "${TARGET_PREFERENCES}"
rsync -a \
  "${MOUNT_POINT}/VoiceOver/" \
  "${TARGET_PREFERENCES}/"
