#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
MATRIX_OS="${1:-}"

case "${MATRIX_OS}" in
  macos-15 | macos-26 | xcode-27) ;;
  *)
    echo "Unsupported macOS test target: ${MATRIX_OS}" >&2
    exit 2
    ;;
esac

readonly MATRIX_OS
readonly BUILD_CONFIGURATION="Release"
readonly BUILD_APP="${REPO_ROOT}/speech/src/build/${BUILD_CONFIGURATION}/GuidepupSpeech.app"
readonly BUILD_APP_INFO="${BUILD_APP}/Contents/Info.plist"
readonly BUILD_BINARY="${BUILD_APP}/Contents/MacOS/GuidepupSpeech"
readonly BUILD_EXTENSION="${BUILD_APP}/Contents/PlugIns/GuidepupSpeechExtension.appex"
readonly BUILD_EXTENSION_INFO="${BUILD_EXTENSION}/Contents/Info.plist"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"
readonly VOICE_IDENTIFIER="dev.guidepup.GuidepupSpeech.GuidepupSpeechExtension.GuidepupSpeechExtension"
readonly SPEECH_VOICE_NAME="GuidepupSpeechExtensionVoice"
readonly EXPECTED_SAY_PROBE="macOS speech extension synthesis probe"
readonly SPEAK_SELECTION_DOMAIN="com.apple.SpeakSelection"
readonly SPEAK_SELECTION_KEY="VoiceOverDefaultVoiceSelections"
readonly LANGUAGE_DETECTION_DOMAIN="com.apple.VoiceOverTouch"
readonly LANGUAGE_DETECTION_KEY="VoiceOverLanguageDetectionEnabled"
readonly EXPECTED_GREETING="Welcome to Guidepup."
readonly EXPECTED_NON_ENGLISH="おはようございます"
readonly PREFS_CONTAINER="${HOME}/Library/Group Containers/group.com.apple.VoiceOver"
readonly PREFS_LIBRARY="${PREFS_CONTAINER}/Library"
readonly PREFS_DIR="${PREFS_LIBRARY}/Preferences"
readonly LOCAL_PLIST="${PREFS_DIR}/com.apple.VoiceOver4.local.plist"
readonly TEMP_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"

PREFS_LINKS=(
  "${PREFS_DIR}/com.apple.VoiceOver4.portable.scrd"
  "${PREFS_DIR}/com.apple.VoiceOver4.portable.scrd.vou"
  "${PREFS_DIR}/com.apple.VoiceOver4.portable.scro"
  "${PREFS_DIR}/com.apple.VoiceOver4.portable.scui"
)

PREFS_LINK_WAS_PRESENT=()
PREFS_LINKS_BACKED_UP=()
PREFS_LINKS_CREATED=()

TEST_DIR="$(mktemp -d "${TEMP_ROOT%/}/guidepup-voiceover.XXXXXX")"
TEST_PREFERENCES="${TEST_DIR}/preferences"
TEST_DEFAULTS="${TEST_PREFERENCES}/VoiceOver/VoiceOver4.portable"
DMG_PATH="${TEST_DIR}/GuidepupVoiceOverPreferences.dmg"
VOLUME_MOUNT="${TEST_DIR}/mounted-preferences"
STREAM_LOG="${TEST_DIR}/speech-stream.log"
LISTENER_ERR_LOG="${TEST_DIR}/speech-listener.err"
APP_GROUP=""
HOST_APP_GROUP=""
BUNDLE_ID=""
SOCKET_DIR=""
SOCKET_PATH=""
LISTENER_PID=""
VOLUME_ATTACHED=0
APP_REGISTERED=0
PLUGIN_ELECTION_CHANGED=0
PORTABLE_LINKS_CREATED=0
SOCKET_CREATED=0
SOCKET_LISTENER_READY=0
SOCKET_DIR_CREATED=0
LOCAL_PLIST_MODIFIED=0
DEFAULTS_MODIFIED=0
SPEAK_SELECTION_MODIFIED=0
LANGUAGE_DETECTION_MODIFIED=0
CLEANUP_FAILED=0
PREFS_CONTAINER_WAS_PRESENT=0
PREFS_LIBRARY_WAS_PRESENT=0
PREFS_DIR_WAS_PRESENT=0
LOCAL_PLIST_WAS_PRESENT=0
SPLASH_DEFAULT_CAPTURED=0

process_is_running() {
  pgrep -x "${1}" >/dev/null 2>&1
}

stream_has_speech() {
  local expected="${1}"

  [[ -f "${STREAM_LOG}" ]] || return 1

  grep -F '"type":"speech"' "${STREAM_LOG}" 2>/dev/null | grep -Fq "${expected}"
}

dump_listener_logs() {
  if [[ -s "${STREAM_LOG}" ]]; then
    echo "--- speech stream stdout ---" >&2
    cat "${STREAM_LOG}" >&2
  fi

  if [[ -s "${LISTENER_ERR_LOG}" ]]; then
    echo "--- speech listener stderr ---" >&2
    cat "${LISTENER_ERR_LOG}" >&2
  fi
}

restart_cfprefsd() {
  local pids
  local pid
  local status

  if pids="$(pgrep -u "${UID}" -x cfprefsd)"; then
    while IFS= read -r pid; do
      [[ -n "${pid}" ]] || continue

      kill "${pid}" || return 1
    done <<<"${pids}"
  else
    status=$?

    [[ "${status}" -eq 1 ]] || return "${status}"
  fi
}

capture_default() {
  local domain="${1}"
  local key="${2}"
  local backup="${3}"
  local error_file="${backup}.error"
  local output

  if defaults read "${domain}" "${key}" >"${backup}" 2>"${error_file}"; then
    rm -f "${error_file}"

    return 0
  fi

  output="$(cat "${error_file}")"

  rm -f "${backup}" "${error_file}"

  case "${output}" in
    *"does not exist"* | *"Could not find key"* | *"not found"*) ;;
    *)
      echo "${output}" >&2

      return 1
      ;;
  esac
}

restore_default() {
  local domain="${1}"
  local key="${2}"
  local backup="${3}"
  local present="${4}"
  local value
  local output

  if [[ -f "${present}" ]]; then
    value="$(cat "${backup}")"

    case "${value}" in
      0) value=false ;;
      1) value=true ;;
    esac

    defaults write "${domain}" "${key}" -bool "${value}"
  elif ! output="$(defaults delete "${domain}" "${key}" 2>&1)"; then
    case "${output}" in
      *"does not exist"* | *"Could not find key"* | *"not found"*) ;;
      *)
        echo "${output}" >&2

        return 1
        ;;
    esac
  fi
}

restore_preference() {
  local domain="${1}"
  local key="${2}"
  local backup="${3}"
  local value
  local output

  if [[ -f "${backup}" ]]; then
    value="$(cat "${backup}")"

    defaults write "${domain}" "${key}" "${value}"
  elif ! output="$(defaults delete "${domain}" "${key}" 2>&1)"; then
    case "${output}" in
      *"does not exist"* | *"Could not find key"* | *"not found"*) ;;
      *)
        echo "${output}" >&2

        return 1
        ;;
    esac
  fi
}

build_speak_selection_preference() {
  local entry

  entry="<dict><key>_type</key><string>Speech.VoiceSelection</string><key>_version</key><integer>0</integer><key>boundLanguage</key><string>en</string><key>voiceId</key><string>${VOICE_IDENTIFIER}</string></dict>"
  printf '<array><string>en</string>%s<string>en-US</string>%s</array>' "${entry}" "${entry}"
}

cleanup_command() {
  local description="${1}"
  shift

  "$@" || {
    echo "Cleanup failed: ${description}" >&2
    CLEANUP_FAILED=1
  }
}

stop_voiceover() {
  if process_is_running "VoiceOver"; then
    /usr/bin/osascript "${SCRIPT_DIR}/stop-vo.applescript"
  fi
}

stop_voiceover_utility() {
  if process_is_running "VoiceOver Utility"; then
    /usr/bin/osascript "${SCRIPT_DIR}/stop-vo-utility.applescript"
  fi
}

cleanup() {
  local exit_code=$?

  trap - EXIT HUP INT TERM
  set +e

  if process_is_running "VoiceOver"; then
    cleanup_command "stop VoiceOver" stop_voiceover
  fi

  if process_is_running "VoiceOver Utility"; then
    cleanup_command "stop VoiceOver Utility" stop_voiceover_utility
  fi

  if [[ -n "${LISTENER_PID}" ]] && kill -0 "${LISTENER_PID}" 2>/dev/null; then
    cleanup_command "stop speech stream listener" kill "${LISTENER_PID}"
    wait "${LISTENER_PID}" 2>/dev/null
    local listener_status=$?
    if [[ "${listener_status}" -ne 0 && "${listener_status}" -lt 129 ]]; then
      echo "Speech stream listener exited with status ${listener_status}" >&2
      CLEANUP_FAILED=1
    fi
  fi

  if [[ "${PORTABLE_LINKS_CREATED}" -eq 1 ]]; then
    local link_index

    for link_index in "${!PREFS_LINKS[@]}"; do
      if [[ "${PREFS_LINKS_CREATED[link_index]:-0}" -eq 1 ]]; then
        cleanup_command "remove portable preference link" rm -f "${PREFS_LINKS[link_index]}"
      fi

      if [[ "${PREFS_LINKS_BACKED_UP[link_index]:-0}" -eq 1 ]]; then
        local link_backup="${TEST_DIR}/preference-link-${link_index}"

        if [[ -e "${link_backup}" || -L "${link_backup}" ]]; then
          cleanup_command "restore existing preference path" mv "${link_backup}" "${PREFS_LINKS[link_index]}"
        elif [[ ! -e "${PREFS_LINKS[link_index]}" && ! -L "${PREFS_LINKS[link_index]}" ]]; then
          echo "Missing backup for ${PREFS_LINKS[link_index]}" >&2
          CLEANUP_FAILED=1
        fi
      fi
    done
  fi

  if [[ "${VOLUME_ATTACHED}" -eq 1 ]]; then
    cleanup_command "detach test preferences volume" hdiutil detach "${VOLUME_MOUNT}"
  fi

  if [[ "${LOCAL_PLIST_MODIFIED}" -eq 1 ]]; then
    if [[ "${LOCAL_PLIST_WAS_PRESENT}" -eq 1 ]]; then
      cleanup_command "restore local VoiceOver preferences" cp -p \
        "${TEST_DIR}/com.apple.VoiceOver4.local.plist" "${LOCAL_PLIST}"
    else
      cleanup_command "remove generated local VoiceOver preferences" rm -f "${LOCAL_PLIST}"
    fi
  fi

  if [[ "${DEFAULTS_MODIFIED}" -eq 1 ]]; then
    if [[ "${SPLASH_DEFAULT_CAPTURED}" -eq 1 ]]; then
      cleanup_command "restore VoiceOver training preference" restore_default \
        com.apple.VoiceOverTraining doNotShowSplashScreen \
        "${TEST_DIR}/doNotShowSplashScreen" \
        "${TEST_DIR}/doNotShowSplashScreen.present"
    fi
  fi

  if [[ "${SPEAK_SELECTION_MODIFIED}" -eq 1 ]]; then
    cleanup_command "restore VoiceOver speech selection" restore_preference \
      "${SPEAK_SELECTION_DOMAIN}" \
      "${SPEAK_SELECTION_KEY}" \
      "${TEST_DIR}/speak-selection"
  fi

  if [[ "${LANGUAGE_DETECTION_MODIFIED}" -eq 1 ]]; then
    cleanup_command "restore VoiceOver language detection" restore_default \
      "${LANGUAGE_DETECTION_DOMAIN}" \
      "${LANGUAGE_DETECTION_KEY}" \
      "${TEST_DIR}/language-detection" \
      "${TEST_DIR}/language-detection"
  fi

  if [[ "${LOCAL_PLIST_MODIFIED}" -eq 1 ||
    "${DEFAULTS_MODIFIED}" -eq 1 ||
    "${SPEAK_SELECTION_MODIFIED}" -eq 1 ||
    "${LANGUAGE_DETECTION_MODIFIED}" -eq 1 ]]; then
    cleanup_command "reload restored preferences" restart_cfprefsd
  fi

  if [[ "${PLUGIN_ELECTION_CHANGED}" -eq 1 ]]; then
    cleanup_command "reset speech extension election" pluginkit -e default -i "${BUNDLE_ID}"
  fi

  if [[ "${APP_REGISTERED}" -eq 1 ]]; then
    cleanup_command "unregister speech app" "${LSREGISTER}" -u "${BUILD_APP}"
  fi

  if [[ "${SOCKET_CREATED}" -eq 1 ]]; then
    cleanup_command "remove speech stream socket" rm -f "${SOCKET_PATH}"
  fi

  if [[ "${SOCKET_DIR_CREATED}" -eq 1 ]]; then
    cleanup_command "remove test-created speech app group" rm -rf "${SOCKET_DIR}"
  fi

  if [[ "${PREFS_CONTAINER_WAS_PRESENT}" -eq 0 ]]; then
    cleanup_command "remove test-created VoiceOver preferences container" rm -rf "${PREFS_CONTAINER}"
  elif [[ "${PREFS_LIBRARY_WAS_PRESENT}" -eq 0 ]]; then
    cleanup_command "remove test-created VoiceOver preferences library" rm -rf "${PREFS_LIBRARY}"
  elif [[ "${PREFS_DIR_WAS_PRESENT}" -eq 0 ]]; then
    cleanup_command "remove test-created VoiceOver preferences directory" rm -rf "${PREFS_DIR}"
  fi

  if [[ "${exit_code}" -eq 0 && "${CLEANUP_FAILED}" -ne 0 ]]; then
    exit_code=1
  fi

  if [[ "${CLEANUP_FAILED}" -eq 0 ]]; then
    cleanup_command "remove temporary test files" rm -rf "${TEST_DIR}"
  else
    echo "Preserving temporary backups for recovery at ${TEST_DIR}" >&2
  fi

  exit "${exit_code}"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! -x "${BUILD_BINARY}" ]]; then
  echo "Built Guidepup Speech binary not found at ${BUILD_BINARY}" >&2

  exit 1
fi

if [[ -d "${PREFS_CONTAINER}" ]]; then
  PREFS_CONTAINER_WAS_PRESENT=1
fi

if [[ -d "${PREFS_LIBRARY}" ]]; then
  PREFS_LIBRARY_WAS_PRESENT=1
fi

if [[ -d "${PREFS_DIR}" ]]; then
  PREFS_DIR_WAS_PRESENT=1
fi

if [[ -L "${LOCAL_PLIST}" ]]; then
  echo "Local VoiceOver preferences are a symlink; refusing to modify them" >&2
  exit 1
elif [[ -e "${LOCAL_PLIST}" && ! -f "${LOCAL_PLIST}" ]]; then
  echo "Local VoiceOver preferences are not a regular file; refusing to modify them" >&2
  exit 1
elif [[ -f "${LOCAL_PLIST}" ]]; then
  LOCAL_PLIST_WAS_PRESENT=1
  cp -p "${LOCAL_PLIST}" "${TEST_DIR}/com.apple.VoiceOver4.local.plist"
fi

capture_default \
  com.apple.VoiceOverTraining \
  doNotShowSplashScreen \
  "${TEST_DIR}/doNotShowSplashScreen"

capture_default \
  "${SPEAK_SELECTION_DOMAIN}" \
  "${SPEAK_SELECTION_KEY}" \
  "${TEST_DIR}/speak-selection"

capture_default \
  "${LANGUAGE_DETECTION_DOMAIN}" \
  "${LANGUAGE_DETECTION_KEY}" \
  "${TEST_DIR}/language-detection"

SPLASH_DEFAULT_CAPTURED=1
if [[ -f "${TEST_DIR}/doNotShowSplashScreen" ]]; then
  touch "${TEST_DIR}/doNotShowSplashScreen.present"
fi

APP_GROUP=$(
  /usr/libexec/PlistBuddy \
    -c "Print :GuidepupAppGroup" \
    "${BUILD_EXTENSION_INFO}"
)
HOST_APP_GROUP=$(
  /usr/libexec/PlistBuddy \
    -c "Print :GuidepupAppGroup" \
    "${BUILD_APP_INFO}"
)

if [[ "${HOST_APP_GROUP}" != "${APP_GROUP}" ]]; then
  echo "GuidepupAppGroup mismatch: host='${HOST_APP_GROUP}' extension='${APP_GROUP}'" >&2
  exit 1
fi

BUNDLE_ID=$(
  /usr/libexec/PlistBuddy \
    -c "Print :CFBundleIdentifier" \
    "${BUILD_EXTENSION_INFO}"
)
SOCKET_DIR="${HOME}/Library/Group Containers/${APP_GROUP}"
SOCKET_PATH="${SOCKET_DIR}/s.sock"

if [[ -e "${SOCKET_PATH}" || -L "${SOCKET_PATH}" ]]; then
  echo "Speech stream socket already exists at ${SOCKET_PATH}; refusing to replace it" >&2
  exit 1
fi

for link_index in "${!PREFS_LINKS[@]}"; do
  link="${PREFS_LINKS[link_index]}"

  if [[ -e "${link}" || -L "${link}" ]]; then
    PREFS_LINK_WAS_PRESENT[link_index]=1
  else
    PREFS_LINK_WAS_PRESENT[link_index]=0
  fi
done

REGISTERED_PLUGIN="$(pluginkit -m -v -p com.apple.AudioUnit -i "${BUNDLE_ID}")"
ALREADY_REGISTERED=0

if [[ "${REGISTERED_PLUGIN}" == *"(no matches)"* ]]; then
  REGISTERED_PLUGIN=""
fi

if [[ -n "${REGISTERED_PLUGIN}" ]]; then
  if ! awk -v expected="${BUILD_EXTENSION}" '
    /^[[:space:]]*Path = / {
      found = 1
      sub(/^[[:space:]]*Path = /, "")
      sub(/[[:space:]]+$/, "")
      if ($0 != expected) {
        unexpected = 1
      }
      next
    }
    /\.appex[[:space:]]*$/ {
      found = 1
      line = $0
      sub(/^[[:space:]]*/, "", line)
      start = index(line, expected)
      if (start == 0 || (start > 1 && substr(line, start - 1, 1) !~ /[[:space:]]/) || substr(line, start + length(expected)) !~ /^[[:space:]]*$/) {
        unexpected = 1
      }
    }
    END {
      exit !(found && !unexpected)
    }
  ' <<<"${REGISTERED_PLUGIN}"; then
    echo "Speech extension is registered outside the expected build path; refusing to alter the existing registration" >&2
    echo "${REGISTERED_PLUGIN}" >&2
    exit 1
  fi

  ALREADY_REGISTERED=1
  echo "Using speech extension already registered at ${BUILD_EXTENSION}"
else
  echo "Registering speech extension"
fi

EXTENDED_ATTRIBUTES="$(xattr -lr "${BUILD_APP}")"

if grep -Fq "com.apple.quarantine" <<<"${EXTENDED_ATTRIBUTES}"; then
  xattr -dr com.apple.quarantine "${BUILD_APP}"
fi

if [[ "${ALREADY_REGISTERED}" -eq 0 ]]; then
  APP_REGISTERED=1
fi

echo "Registering trusted speech app with Launch Services"
"${LSREGISTER}" -f -R -trusted "${BUILD_APP}"

echo "Enabling speech extension"
PLUGIN_ELECTION_CHANGED=1
pluginkit -e use -i "${BUNDLE_ID}"

PLUGIN_LIST=""
for attempt in {1..50}; do
  PLUGIN_LIST="$(pluginkit -m -v -p com.apple.AudioUnit)"
  if grep -Fq "${BUNDLE_ID}" <<<"${PLUGIN_LIST}"; then
    break
  fi

  sleep 0.1
done

if ! grep -Fq "${BUNDLE_ID}" <<<"${PLUGIN_LIST}"; then
  echo "${PLUGIN_LIST}" >&2
  echo "Guidepup Speech Audio Unit was not registered" >&2
  exit 1
fi

echo "Updating available Guidepup speech voices"

open -W -n -g -j "${BUILD_APP}" --args --register

REGISTER_OUTPUT="$("${BUILD_BINARY}" --register)"

if ! grep -Fq '"type":"registered"' <<<"${REGISTER_OUTPUT}"; then
  echo "Unexpected output from GuidepupSpeech --register: ${REGISTER_OUTPUT}" >&2

  exit 1
fi

echo "Checking Guidepup speech voice registration"
SPEECH_VOICES=""

for attempt in {1..60}; do
  SPEECH_VOICES="$(say -v '?')"

  if grep -Fq "${SPEECH_VOICE_NAME}" <<<"${SPEECH_VOICES}"; then
    break
  fi

  sleep 0.5
done

if ! grep -Fq "${SPEECH_VOICE_NAME}" <<<"${SPEECH_VOICES}"; then
  echo "${SPEECH_VOICES}" >&2
  echo "Guidepup speech voice was not listed by say" >&2
  exit 1
fi

echo "Preparing VoiceOver preferences"

DEFAULTS_MODIFIED=1
LOCAL_PLIST_MODIFIED=1
SPEAK_SELECTION_MODIFIED=1

defaults write com.apple.VoiceOverTraining doNotShowSplashScreen -bool true
defaults write \
  "${SPEAK_SELECTION_DOMAIN}" \
  "${SPEAK_SELECTION_KEY}" \
  "$(build_speak_selection_preference)"

# Otherwise VoiceOver reads other languages with Apple's voices, which never
# reach the speech stream
LANGUAGE_DETECTION_MODIFIED=1
defaults write "${LANGUAGE_DETECTION_DOMAIN}" "${LANGUAGE_DETECTION_KEY}" -bool false

echo "Validating Guidepup Speech Audio Unit"
auval -v ausp gpsp GPUP

if [[ ! -f "${LOCAL_PLIST}" ]]; then
  LOCAL_PLIST_MODIFIED=1

  if ! process_is_running "VoiceOver"; then
    swift "${SCRIPT_DIR}/start-vo.swift"
  fi

  for attempt in {1..100}; do
    [[ -f "${LOCAL_PLIST}" ]] && break

    sleep 0.5
  done

  if [[ ! -f "${LOCAL_PLIST}" ]]; then
    echo "VoiceOver preferences were not created at ${LOCAL_PLIST}" >&2

    exit 1
  fi

  stop_voiceover
fi

PORTABLE_IDENTIFIER=$(
  /usr/libexec/PlistBuddy \
    -c "Print :identifier" \
    "${REPO_ROOT}/preferences/src/${MATRIX_OS}/VoiceOver/VoiceOver4.portable/voidentifier"
)

if ! /usr/libexec/PlistBuddy -c "Print :SCRCUserDefaultsAlwaysUsePortableIDs" "${LOCAL_PLIST}" >/dev/null 2>&1; then
  LOCAL_PLIST_MODIFIED=1

  /usr/libexec/PlistBuddy \
    -c "Add :SCRCUserDefaultsAlwaysUsePortableIDs array" \
    "${LOCAL_PLIST}"
fi

if ! /usr/libexec/PlistBuddy -c "Print :SCRCUserDefaultsAlwaysUsePortableIDs" "${LOCAL_PLIST}" | grep -Fxq "${PORTABLE_IDENTIFIER}"; then
  LOCAL_PLIST_MODIFIED=1
  INDEX=$(
    /usr/libexec/PlistBuddy \
      -c "Print :SCRCUserDefaultsAlwaysUsePortableIDs" \
      "${LOCAL_PLIST}" |
      tail -n +2 |
      wc -l |
      tr -d '[:space:]'
  )

  /usr/libexec/PlistBuddy \
    -c "Add :SCRCUserDefaultsAlwaysUsePortableIDs:${INDEX} string ${PORTABLE_IDENTIFIER}" \
    "${LOCAL_PLIST}"
fi

echo "Creating test preferences volume"
cp -R "${REPO_ROOT}/preferences/src/${MATRIX_OS}" "${TEST_PREFERENCES}"

/usr/libexec/PlistBuddy \
  -c "Set :SCRCategories_SCRCategorySystemWide_SCRSpeechLanguages_default_SCRSpeechComponentSettings_SCRVoiceIdentifier ${VOICE_IDENTIFIER}" \
  "${TEST_DEFAULTS}/default.plist"

plutil -convert binary1 "${TEST_DEFAULTS}/default.plist"
plutil -convert binary1 "${TEST_DEFAULTS}/master.plist"

mkdir -p "${VOLUME_MOUNT}"
hdiutil create \
  -fs APFS \
  -volname GuidepupVoiceOverPreferences \
  -srcfolder "${TEST_PREFERENCES}" \
  -format UDRW \
  -ov \
  "${DMG_PATH}"

hdiutil attach "${DMG_PATH}" -mountpoint "${VOLUME_MOUNT}"
VOLUME_ATTACHED=1

VO_PORTABLE="${VOLUME_MOUNT}/VoiceOver/VoiceOver4.portable"
PORTABLE_LINKS_CREATED=1
for link_index in "${!PREFS_LINKS[@]}"; do
  if [[ "${PREFS_LINK_WAS_PRESENT[link_index]}" -eq 1 ]]; then
    PREFS_LINKS_BACKED_UP[link_index]=1
    mv "${PREFS_LINKS[link_index]}" "${TEST_DIR}/preference-link-${link_index}"
  fi

  PREFS_LINKS_CREATED[link_index]=1
  ln -s "${VO_PORTABLE}" "${PREFS_LINKS[link_index]}"
done
restart_cfprefsd

echo "Starting speech stream listener"

if [[ ! -d "${SOCKET_DIR}" ]]; then
  SOCKET_DIR_CREATED=1
fi

SOCKET_CREATED=1
"${BUILD_BINARY}" --listen >"${STREAM_LOG}" 2>"${LISTENER_ERR_LOG}" &
LISTENER_PID=$!

for attempt in {1..50}; do
  if ! kill -0 "${LISTENER_PID}" 2>/dev/null; then
    break
  fi

  if [[ -f "${STREAM_LOG}" ]] && grep -Fq '"type":"ready"' "${STREAM_LOG}"; then
    SOCKET_LISTENER_READY=1
    break
  fi

  sleep 0.1
done

if [[ "${SOCKET_LISTENER_READY}" -eq 0 ]]; then
  echo "Speech stream listener did not become ready at ${SOCKET_PATH}" >&2
  dump_listener_logs
  exit 1
fi

echo "Probing Guidepup speech voice"
say -v "${SPEECH_VOICE_NAME}" "${EXPECTED_SAY_PROBE}"

for attempt in {1..50}; do
  if stream_has_speech "${EXPECTED_SAY_PROBE}"; then
    break
  fi

  sleep 0.1
done

if ! stream_has_speech "${EXPECTED_SAY_PROBE}"; then
  echo "Speech voice probe was not received through the Guidepup Speech extension" >&2
  dump_listener_logs
  exit 1
fi

echo "Initializing VoiceOver preferences"
/usr/bin/osascript "${SCRIPT_DIR}/start-vo-utility.applescript"
sleep 5
/usr/bin/osascript "${SCRIPT_DIR}/stop-vo-utility.applescript"
sleep 1

echo "Starting VoiceOver and checking speech stream"
swift "${SCRIPT_DIR}/start-vo.swift"

for attempt in {1..100}; do
  if stream_has_speech "${EXPECTED_GREETING}"; then
    break
  fi

  sleep 0.1
done

if ! stream_has_speech "${EXPECTED_GREETING}"; then
  echo "Portable greeting was not received through the Guidepup Speech extension" >&2
  dump_listener_logs
  exit 1
fi

echo "Portable greeting was received through the Guidepup Speech extension"

echo "Checking other languages reach the speech stream"
/usr/bin/osascript -e "tell application \"VoiceOver\" to output \"${EXPECTED_NON_ENGLISH}\""

for attempt in {1..50}; do
  if stream_has_speech "${EXPECTED_NON_ENGLISH}"; then
    break
  fi

  sleep 0.1
done

if ! stream_has_speech "${EXPECTED_NON_ENGLISH}"; then
  echo "Non-English speech was not received through the Guidepup Speech extension" >&2
  dump_listener_logs
  exit 1
fi

echo "Non-English speech was received through the Guidepup Speech extension"
