#!/bin/bash
# Runs inside the container that tool/secret-service-check.sh builds, under
# dbus-run-session, against a real gnome-keyring. Test values only: it never
# sees real credentials, and secret-tool search output is filtered so no value
# is printed.
export USER=tester
pass=0; fail=0
ok()  { echo "PASS  $1"; pass=$((pass+1)); }
bad() { echo "FAIL  $1"; fail=$((fail+1)); }
expect_exit() { local want=$1 name=$2; shift 2; out=$("$@" 2>&1); got=$?; [ "$got" = "$want" ] && ok "$name (exit $got)" || { bad "$name: exit $got, wanted $want"; echo "$out" | sed 's/^/      /'; }; }

eval "$(printf 'keyring-test-pass' | gnome-keyring-daemon --unlock --components=secrets)"
sleep 1
cd /app

echo "--- doctor";   frk doctor 2>&1 | grep 'secret store' | sed 's/^/      /'
frk doctor 2>&1 | grep -q 'Secret Service via secret-tool' && ok "doctor reports the Secret Service" || bad "doctor line"

echo "--- set / exists / attributes"
printf 'value-one-abc' | frk secrets set secret-service:frk:selftest --stdin >/dev/null 2>&1 && ok "set" || bad "set"
expect_exit 0 "exists after set" frk secrets exists secret-service:frk:selftest
attrs=$(secret-tool search application frk service frk:selftest 2>&1 | grep -v '^secret ')
echo "$attrs" | sed 's/^/      /'
echo "$attrs" | grep -q 'attribute.application = frk' && echo "$attrs" | grep -q 'label = frk: frk:selftest' && ok "item has application=frk and label" || bad "attributes"
[ "$(secret-tool lookup service frk:selftest account tester)" = value-one-abc ] && ok "value reads back exactly" || bad "value read back"

echo "--- old-style item"
printf 'old-legacy-val' | secret-tool store --label=legacy service frk:legacy account tester
expect_exit 0 "old item is read" frk secrets exists secret-service:frk:legacy
printf 'new-val-xyz' | frk secrets set secret-service:frk:legacy --stdin >/dev/null 2>&1 && ok "update old item" || bad "update old item"
n=$(secret-tool search --all service frk:legacy account tester 2>/dev/null | grep -c '^label')
[ "$n" = 1 ] && ok "one item left after update" || bad "items after update: $n"
[ "$(secret-tool lookup service frk:legacy account tester)" = new-val-xyz ] && ok "new value reads back" || bad "new value"

echo "--- delete"
expect_exit 0 "delete" frk secrets delete secret-service:frk:legacy --yes
expect_exit 1 "exists after delete" frk secrets exists secret-service:frk:legacy

echo "--- locked keyring"
dbus-send --session --dest=org.freedesktop.secrets --print-reply /org/freedesktop/secrets \
  org.freedesktop.Secret.Service.Lock array:objpath:/org/freedesktop/secrets/collection/login >/dev/null 2>&1 \
  && echo "      login collection locked" || echo "      (could not lock)"
out=$(timeout 20 frk secrets exists secret-service:frk:selftest 2>&1); code=$?
echo "$out" | sed 's/^/      /'; echo "      exit $code"
echo "$out" | grep -q 'Secret Service could not be used' && ok "locked keyring is not reported as missing" || bad "locked keyring reported as: $(echo "$out" | head -1)"

echo "--- no Secret Service"
out=$(env -u DBUS_SESSION_BUS_ADDRESS DISPLAY= frk secrets exists secret-service:frk:selftest 2>&1); code=$?
echo "$out" | sed 's/^/      /'
echo "$out" | grep -q 'Secret Service could not be used' && ok "no service is not reported as missing" || bad "no service reported as: $(echo "$out" | head -1)"
env -u DBUS_SESSION_BUS_ADDRESS DISPLAY= frk doctor 2>&1 | grep 'secret store' | sed 's/^/      /'

echo; echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
