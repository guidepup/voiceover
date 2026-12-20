#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
SPEECH_DIR="${REPO_ROOT}/speech/src"
BUILD_DIR="${SPEECH_DIR}/build"
BUILD_CONFIGURATION="Release"
APP_PATH="${BUILD_DIR}/${BUILD_CONFIGURATION}/GuidepupSpeech.app"
OUTPUT_ZIP="${REPO_ROOT}/guidepup-speech-macos.zip"

rm -rf "${BUILD_DIR}"
rm -f "${OUTPUT_ZIP}"

cleanup() {
  local exit_code=$?

  trap - EXIT

  if [[ "${exit_code}" -ne 0 ]]; then
    rm -f "${OUTPUT_ZIP}"
  fi

  exit "${exit_code}"
}

trap cleanup EXIT

cd ${SPEECH_DIR}

xcodebuild \
  -project "${REPO_ROOT}/speech/src/GuidepupSpeechExtension.xcodeproj" \
  -target GuidepupSpeech \
  -configuration "${BUILD_CONFIGURATION}" \
  build \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=YES \
  DEVELOPMENT_TEAM=

cd ..

if [[ ! -d "${APP_PATH}" ]]; then
  echo "Speech app was not produced at ${APP_PATH}" >&2

  exit 1
fi

ditto -c -k --sequesterRsrc --keepParent \
  "${APP_PATH}" \
  "${OUTPUT_ZIP}"
