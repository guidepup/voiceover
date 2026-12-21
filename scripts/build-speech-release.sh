#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
SPEECH_DIR="${REPO_ROOT}/speech/src"
BUILD_DIR="${SPEECH_DIR}/build"
APP_PATH="${BUILD_DIR}/Release/GuidepupSpeech.app"
OUTPUT_ZIP="${REPO_ROOT}/guidepup-speech-macos.zip"

: "${RUNNER_TEMP:?Run this script on a disposable GitHub Actions runner}"
: "${APPLE_CERTIFICATE_BASE64:?Add the APPLE_CERTIFICATE_BASE64 environment secret}"
: "${APPLE_CERTIFICATE_PASSWORD:?Add the APPLE_CERTIFICATE_PASSWORD environment secret}"
: "${APPLE_TEAM_ID:?Add the APPLE_TEAM_ID environment variable}"
: "${APPLE_NOTARY_KEY_BASE64:?Add the APPLE_NOTARY_KEY_BASE64 environment secret}"
: "${APPLE_NOTARY_KEY_ID:?Add the APPLE_NOTARY_KEY_ID environment variable}"
: "${APPLE_NOTARY_ISSUER_ID:?Add the APPLE_NOTARY_ISSUER_ID environment variable}"

export -n APPLE_NOTARY_KEY_BASE64

rm -rf "${BUILD_DIR}"
rm -f "${OUTPUT_ZIP}"

WORK_DIR="$(mktemp -d "${RUNNER_TEMP%/}/guidepup-release.XXXXXX")"
KEYCHAIN="${WORK_DIR}/signing.keychain-db"
CERTIFICATE="${WORK_DIR}/signing.p12"
KEY_PATH="${WORK_DIR}/notary.p8"
ARCHIVE="${WORK_DIR}/speech.zip"

cleanup() {
  local exit_code=$?

  trap - EXIT

  if [[ -f "${KEYCHAIN}" ]] && ! security delete-keychain "${KEYCHAIN}"; then
    exit_code=1
  fi

  rm -rf "${WORK_DIR}"

  exit "${exit_code}"
}

trap cleanup EXIT

KEYCHAIN_PASSWORD="$(openssl rand -hex 32)"

echo "::add-mask::${KEYCHAIN_PASSWORD}"

security create-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security set-keychain-settings -lut 1800 "${KEYCHAIN}"
security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"

printf '%s' "${APPLE_CERTIFICATE_BASE64}" | base64 -D > "${CERTIFICATE}"

security import "${CERTIFICATE}" -k "${KEYCHAIN}" -f pkcs12 \
  -P "${APPLE_CERTIFICATE_PASSWORD}" -T /usr/bin/codesign

rm -f "${CERTIFICATE}"

unset APPLE_CERTIFICATE_BASE64 APPLE_CERTIFICATE_PASSWORD

security set-key-partition-list -S apple-tool:,apple: -s -k "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security list-keychains -d user -s "${KEYCHAIN}"

cd "${SPEECH_DIR}"

xcodebuild \
  -project GuidepupSpeechExtension.xcodeproj \
  -target GuidepupSpeech \
  -configuration Release \
  build \
  "CODE_SIGN_IDENTITY=Developer ID Application" \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=YES \
  "DEVELOPMENT_TEAM=${APPLE_TEAM_ID}" \
  "TeamIdentifierPrefix=${APPLE_TEAM_ID}." \
  REGISTER_APP_GROUPS=NO \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  "ARCHS=arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO

security delete-keychain "${KEYCHAIN}"

printf '%s' "${APPLE_NOTARY_KEY_BASE64}" | base64 -D > "${KEY_PATH}"

unset APPLE_NOTARY_KEY_BASE64

AUTH=(--key "${KEY_PATH}" --key-id "${APPLE_NOTARY_KEY_ID}" --issuer "${APPLE_NOTARY_ISSUER_ID}")

ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ARCHIVE}"

if ! RESULT="$(xcrun notarytool submit "${ARCHIVE}" "${AUTH[@]}" --wait --timeout 30m --output-format json)" ||
  ! jq -e '.status == "Accepted"' <<< "${RESULT}" > /dev/null; then
  echo "Apple notarization did not succeed; refusing to publish the speech archive." >&2

  printf '%s\n' "${RESULT}" >&2

  if SUBMISSION_ID="$(jq -er '.id // empty' <<< "${RESULT}")"; then
    xcrun notarytool log "${SUBMISSION_ID}" "${AUTH[@]}"
  fi

  exit 1
fi

printf '%s\n' "${RESULT}"
xcrun stapler staple "${APP_PATH}"
syspolicy_check distribution "${APP_PATH}"

rm "${ARCHIVE}"
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ARCHIVE}"
mv -f "${ARCHIVE}" "${OUTPUT_ZIP}"
