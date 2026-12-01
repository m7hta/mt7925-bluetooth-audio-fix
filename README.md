# MT7925 Bluetooth audio fix (Linux)

Fix for **MediaTek MT7925 / Filogic 360** Bluetooth on Linux (Fedora, Arch, Ubuntu, …):

1. Earbuds/headset **do not auto-connect** — you reconnect by hand every time.
2. Once connected, audio **stutters or cuts out** (`xyz dash xyz dash`), sometimes
   dropping the connection entirely.

Both are fixable without patching the kernel.

```
Symptoms:  choppy / stuttering Bluetooth audio, random disconnects, audio cut
           "Missing completion reports for packet ... Bluetooth adapter firmware bug?"
           "ACL packet for unknown connection handle" in dmesg
           headphones connected but no sound / sound keeps breaking up
Chip:      MediaTek MT7925 (PCI 14c3:7925, USB BT 0e8d:e111)
Stack:     BlueZ 5.7x+ / PipeWire / WirePlumber on systemd distros
Tested on: ThinkPad E14 Gen 8, Fedora 45, kernel 7.3.6, BlueZ 5.88,
           PipeWire 1.6.12, WirePlumber 0.5.19, ALT Buds (AAC + SBC-XQ)
```

<details>
<summary>Common search queries this page answers</summary>

- MediaTek MT7925 Bluetooth audio stutter / crackling / cutting out Linux
- MT7925 bluetooth headphones keep disconnecting Fedora
- “Missing completion reports for packet” Bluetooth adapter firmware bug
- Bluetooth earbuds won't auto-connect Linux, must connect manually
- PipeWire Bluetooth audio stuttering fix / change Bluetooth codec to SBC-XQ
- thinkpad bluetooth audio choppy
- MT7925 vs RTL8852BE Bluetooth audio dropout

</details>

## TL;DR

```bash
# 1. Force SBC-XQ and stop the AAC packet loss
mkdir -p ~/.config/wireplumber/wireplumber.conf.d
cp fix/51-bluez-sbcxq.conf ~/.config/wireplumber/wireplumber.conf.d/
systemctl --user restart wireplumber pipewire pipewire-pulse

# 2. Auto-connect trusted devices on login
install -Dm755 fix/bt-autoconnect.sh ~/.local/bin/bt-autoconnect.sh
install -Dm644 fix/bt-autoconnect.service ~/.config/systemd/user/bt-autoconnect.service
systemctl --user daemon-reload
systemctl --user enable --now bt-autoconnect.service
```

Reconnect the headset once after restarting the audio stack — the A2DP endpoint
is re-registered and the first connect after that is what picks up the new config.

## Why it breaks

### Stuttering audio: AAC on MT7925

PipeWire logs this while the audio cuts out:

```
spa.bluez5.sink.media: Missing completion reports for packet (0 suppressed): Bluetooth adapter firmware bug?
spa.bluez5.sink.media: connection (/org/bluez/hci0/dev_XX/fd0) terminated unexpectedly
pw.node: (bluez_output.XX.1-106) running -> error (Received error event)
```

The controller stops returning transmit-completion events for A2DP packets, so
the host runs out of credits, the buffer underruns, and you hear the stutter.
The same "missing completion reports" pattern is reported on other combo chips
(Realtek RTL8852BE) — it is the firmware/controller path, not your headphones.

SBC-XQ runs at a comfortable bitrate without triggering it. That is why the
config pins `bluez5.codecs = [ sbc_xq msbc cvsd ]`:

| Profile | Codec | Status on MT7925 |
| --- | --- | --- |
| A2DP Sink (AAC) | AAC | stutters / drops |
| A2DP Sink (SBC-XQ) | SBC-XQ | stable |
| Headset Head Unit | mSBC / CVSD | works (mic kept) |

Keeping `msbc`/`cvsd` in the list matters: if you only allow `sbc_xq`, the
headset **mic disappears** and call apps have no input device.

### "It connects but there is no sound"

This is the most misleading failure. A plain `bluetoothctl connect <MAC>` often
brings the device up over **LE only**:

```bash
$ bluetoothctl info <MAC> | grep -E 'Connected|BREDR|LE\.'
	Connected: yes
	BREDR.Connected: no      # <-- audio bearer is NOT up
	LE.Connected: yes
```

Bluetooth says "connected", GNOME shows it as connected, but BREDR — the bearer
that carries A2DP — never came up, so no audio card and no sink exist. There is
nothing to play into.

Force the audio bearer by connecting the **Audio Sink UUID** instead:

```bash
bluetoothctl connect <MAC> 0000110b-0000-1000-8000-00805f9b34fb
```

That produces `BREDR.Connected: yes` and the card appears. `bt-autoconnect.sh`
does this automatically: it verifies `BREDR.Connected`, and if it only got an LE
link it disconnects and retries with the A2DP UUID.

Always verify with `BREDR.Connected`, never with `Connected` alone.

### Not auto-connecting

BlueZ's policy plugin only reconnects after a *link loss*, and the adapter
comes up **not connectable**, so the headset cannot page the host back:

```bash
$ busctl --system get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Connectable
b false
```

`bt-autoconnect.sh` handles this from the host side: on login it walks the
paired devices and connects the trusted ones, with retries.

### Controller resets (firmware reloads)

If the adapter drops mid-stream and reloads firmware:

```
Bluetooth: hci0: Loading BT firmware: mediatek/mt7925/BT_RAM_CODE_MT7925_1_1_hdr.bin
```

check how many times it happened this boot:

```bash
journalctl -b -k | grep -c 'Loading BT firmware'
```

A handful at boot is normal. Repeated reloads during playback mean the
controller is crashing. Worth doing, in this order:

```bash
# 1. Wi-Fi power save off (MT7925 shares one radio; this is the big one)
nmcli con mod "<your-wifi>" 802-11-wireless.powersave 2
nmcli con up "<your-wifi>"
iw dev wlan0 get power_save     # expect: off

# 2. Disable USB autosuspend for the Bluetooth side
echo 'options btusb enable_autosuspend=N' | sudo tee /etc/modprobe.d/btusb-no-autosuspend.conf
sudo modprobe -r btusb && sudo modprobe btusb
```

Note: on a NetworkManager system `iw dev wlan0 set power_save off` may fail with
`Operation not permitted` because NM owns the interface — use `nmcli` above.

If reloads continue with both applied, it is a firmware/driver issue: try the
previous kernel, or wait for a newer `linux-firmware`.

## Verify it worked

```bash
# Codec should be sbc_xq, not aac
pw-dump | grep -o '"api.bluez5.codec"[^,]*'

# Should be quiet during playback
journalctl --user -f | grep -Ei 'missing completion|terminated unexpectedly'
```

## If it still stutters

- **Wi-Fi coexistence.** MT7925 shares one radio between Wi-Fi and Bluetooth.
  On 2.4 GHz or a congested 5 GHz channel, Bluetooth gets starved. Move Wi-Fi to
  a clean 5 GHz channel, or test with Wi-Fi off.
- **Distance / obstacles.** Below about -75 dBm RSSI, packet loss returns
  regardless of codec: `bluetoothctl info <MAC> | grep RSSI`.
- **Try plain SBC.** Some buds implement SBC-XQ badly; use `sbc` instead of
  `sbc_xq` in the config and restart the audio stack.
- **Firmware.** Update `linux-firmware`; MT7925 Bluetooth firmware is still
  moving. On Fedora: `sudo dnf upgrade linux-firmware`.
- **Disable LE-side pairing clutter.** If you see `ACL packet for unknown
  connection handle` spam, it is usually a stale LE link from another phone;
  it is cosmetic unless audio drops at the same moment.

## Files

| File | Purpose |
| --- | --- |
| `fix/51-bluez-sbcxq.conf` | WirePlumber: pin A2DP to SBC-XQ, keep HFP mic |
| `fix/bt-autoconnect.sh` | Connect trusted paired devices on login |
| `fix/bt-autoconnect.service` | systemd --user unit for the script |

## Tested / not tested

Verified on the machine above: AAC produced the `Missing completion reports`
errors during real use (several times in one session), and SBC-XQ played 20s of
continuous audio with **zero** errors; HFP mSBC profile switches and gives a
working mic.

Not a guaranteed repro: a clean 90-second AAC run sometimes passes with no
errors. The failure is intermittent — it shows up under load and Wi-Fi
coexistence. Treat SBC-XQ as the reliable path, not a universal law.

## Did this fix it for you?

- **Still stuttering?** [Open a bug report](https://github.com/m7hta/mt7925-bluetooth-audio-fix/issues/new?template=bug_report.yml).
  The form asks for codec state, firmware version, RSSI and Wi-Fi band — those are
  what tell "config not applied" apart from "controller genuinely broken".
- **Working?** [Add your setup](https://github.com/m7hta/mt7925-bluetooth-audio-fix/issues/new?template=working_config.yml).
  A confirmed laptop + headset pair is the most useful thing you can contribute:
  it lets the next person match their hardware.
- Found a better fix? Pull requests are welcome; `shellcheck` runs in CI.

## License

MIT
