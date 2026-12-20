#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
MATRIX_OS="${1:-}"

case "${MATRIX_OS}" in

  macos-15 | macos-26 | xcode-27) ;;

  *)
    echo "Unsupported macOS preferences target: ${MATRIX_OS}" >&2
    exit 2
    ;;

esac

readonly MATRIX_OS
readonly SOURCE_PREFERENCES="${REPO_ROOT}/preferences/src/${MATRIX_OS}"
readonly OUTPUT_DMG="${REPO_ROOT}/guidepup-voiceover-preferences-${MATRIX_OS}.dmg"
readonly TEMP_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"

rm -f "${OUTPUT_DMG}"

WORK_DIR="$(mktemp -d "${TEMP_ROOT%/}/guidepup-preferences.XXXXXX")"
TEST_PREFERENCES="${WORK_DIR}/preferences"

cleanup() {
  local exit_code=$?

  trap - EXIT

  rm -rf "${WORK_DIR}"

  if [[ "${exit_code}" -ne 0 ]]; then
    rm -f "${OUTPUT_DMG}"
  fi

  exit "${exit_code}"
}

trap cleanup EXIT

cp -R "${SOURCE_PREFERENCES}" "${TEST_PREFERENCES}"

plutil -convert binary1 "${TEST_PREFERENCES}/VoiceOver/VoiceOver4.portable/default.plist"
plutil -convert binary1 "${TEST_PREFERENCES}/VoiceOver/VoiceOver4.portable/master.plist"

hdiutil create \
  -fs APFS \
  -volname "guidepup-voiceover-preferences-${MATRIX_OS}" \
  -srcfolder "${TEST_PREFERENCES}" \
  -format UDRW \
  -ov \
  "${OUTPUT_DMG}"
