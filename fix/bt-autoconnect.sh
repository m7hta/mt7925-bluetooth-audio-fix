#!/bin/sh
# Connect all trusted Bluetooth audio devices on login.
# No hardcoded MAC: works with any paired headset/speaker.
#
# Usage:
#   bt-autoconnect.sh              # connect every trusted paired device
#   BT_ADDRESS=AA:BB:CC:DD:EE:FF bt-autoconnect.sh   # one specific device

set -u

# Wait for the controller to be powered.
i=0
while [ "$i" -lt 40 ]; do
    if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
        break
    fi
    i=$((i + 1))
    sleep 1
done

connect_device() {
    addr="$1"
    # Already connected? Nothing to do.
    if bluetoothctl info "$addr" 2>/dev/null | grep -q "Connected: yes"; then
        return 0
    fi
    # Only try devices we trust, so we never wake up random seen-but-unpaired gear.
    if ! bluetoothctl info "$addr" 2>/dev/null | grep -q "Trusted: yes"; then
        return 0
    fi
    for attempt in 1 2 3 4 5; do
        bluetoothctl connect "$addr" >/dev/null 2>&1
        sleep 2
        if bluetoothctl info "$addr" 2>/dev/null | grep -q "Connected: yes"; then
            echo "connected $addr"
            return 0
        fi
        sleep 2
    done
    echo "failed  $addr"
    return 1
}

if [ -n "${BT_ADDRESS:-}" ]; then
    connect_device "$BT_ADDRESS"
    exit 0
fi

# Walk every known device and connect the trusted ones.
bluetoothctl devices 2>/dev/null | awk '{print $2}' | while read -r addr; do
    [ -n "$addr" ] && connect_device "$addr"
done
