#!/bin/sh
# Connect trusted Bluetooth audio devices on login.
#
# Why the A2DP UUID matters: a plain `bluetoothctl connect <MAC>` often brings
# the device up over LE only. BlueZ reports "Connected: yes" and the device
# looks fine, but BREDR (the audio bearer) never connects, so no A2DP profile
# exists and there is no sound. Connecting the Audio Sink UUID explicitly
# forces BREDR up.
#
# Usage:
#   bt-autoconnect.sh                                # all trusted paired devices
#   BT_ADDRESS=AA:BB:CC:DD:EE:FF bt-autoconnect.sh   # one specific device

set -u

A2DP_SINK_UUID="0000110b-0000-1000-8000-00805f9b34fb"

# Wait for the controller to be powered (up to ~40s).
i=0
while [ "$i" -lt 40 ]; do
    bluetoothctl show 2>/dev/null | grep -q "Powered: yes" && break
    i=$((i + 1))
    sleep 1
done

# True only when the audio bearer is actually up.
audio_ready() {
    bluetoothctl info "$1" 2>/dev/null | grep -q "BREDR.Connected: yes"
}

connect_device() {
    addr="$1"

    audio_ready "$addr" && return 0

    # Never wake up random seen-but-unpaired gear.
    bluetoothctl info "$addr" 2>/dev/null | grep -q "Trusted: yes" || return 0

    for _ in 1 2 3; do
        # Plain connect first: cheapest, and correct for devices that already
        # bond over BREDR. Verify BREDR, not just "Connected".
        bluetoothctl connect "$addr" >/dev/null 2>&1
        sleep 2
        audio_ready "$addr" && { echo "connected $addr"; return 0; }

        # LE-only result: force the audio bearer up.
        bluetoothctl disconnect "$addr" >/dev/null 2>&1
        sleep 1
        bluetoothctl connect "$addr" "$A2DP_SINK_UUID" >/dev/null 2>&1
        sleep 2
        audio_ready "$addr" && { echo "connected $addr (a2dp)"; return 0; }
    done

    echo "failed  $addr"
    return 1
}

if [ -n "${BT_ADDRESS:-}" ]; then
    connect_device "$BT_ADDRESS"
else
    # Walk every known device; one failure must not abort the rest.
    for addr in $(bluetoothctl devices 2>/dev/null | awk '{print $2}'); do
        [ -n "$addr" ] && connect_device "$addr"
    done
fi

# Always exit 0: a headset that is simply switched off must not mark the
# systemd unit failed. Failures are logged above.
exit 0
