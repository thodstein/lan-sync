#!/usr/bin/env bash
# Android emulator smoke: установка x86_64 APK, запуск MainActivity на API 36,
# проверка процесса/UI через uiautomator и отсутствия FATAL EXCEPTION в logcat.
set -euo pipefail

APK=$(find apk -name '*x86_64*release.apk' -print -quit)
if [ -z "$APK" ]; then
  echo "::error::x86_64 release APK не найден"
  ls -R apk
  exit 1
fi
echo "Устанавливаем $APK"
adb wait-for-device
adb install -r "$APK"
adb logcat -c
adb shell am start -W -n com.lansync.lan_sync/.MainActivity

RUNNING=0
for _ in $(seq 1 15); do
  if adb shell pidof com.lansync.lan_sync >/dev/null 2>&1; then
    RUNNING=1
    break
  fi
  sleep 2
done
if [ "$RUNNING" -ne 1 ]; then
  echo "::error::Процесс com.lansync.lan_sync не запустился"
  adb logcat -d -t 300
  exit 1
fi

sleep 10
adb logcat -d -t 1000 > /tmp/lansync-logcat.txt || true
if grep -E "FATAL EXCEPTION|AndroidRuntime.*com\.lansync\.lan_sync" /tmp/lansync-logcat.txt; then
  echo "::error::Обнаружено падение приложения в logcat"
  adb logcat -d -t 300
  exit 1
fi

adb shell dumpsys activity activities > /tmp/lansync-activities.txt
if ! grep -q 'com.lansync.lan_sync' /tmp/lansync-activities.txt; then
  echo "::error::Активность LAN Sync не найдена в dumpsys activity"
  head -n 80 /tmp/lansync-activities.txt
  exit 1
fi

adb shell uiautomator dump /sdcard/window.xml >/dev/null 2>&1 || true
if adb shell test -f /sdcard/window.xml; then
  adb shell cat /sdcard/window.xml > /tmp/lansync-window.xml
  if ! grep -q 'com.lansync.lan_sync' /tmp/lansync-window.xml; then
    echo "::error::UI-иерархия не содержит пакет LAN Sync"
    head -c 1200 /tmp/lansync-window.xml
    exit 1
  fi
fi

adb shell am force-stop com.lansync.lan_sync
echo "Android smoke OK: установлено, запущено и UI-проверено на API 36 эмуляторе"
