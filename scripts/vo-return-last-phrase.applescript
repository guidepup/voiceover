#!/usr/bin/osascript

delay 1

with timeout of 30 seconds
  tell application "VoiceOver"
    with transaction
      return content of last phrase
    end transaction
  end tell
end timeout
