#!/bin/sh
# The radio lines of the card report (nix/image/pi-report.sh), with fake kernel logs and fake wifiutil and btutil:
# QEMU has no radio, so this is the automatic test of what the board is going to write.
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && git init -q . && git apply --include=nix/image/pi-report.sh "$root/patches/puredarwin-bcm2837-nix-image.patch" &&
    git apply --include=nix/image/pi-report.sh "$root/patches/puredarwin-kernel-functions.patch" &&
    git apply --include=nix/image/pi-report.sh "$root/patches/puredarwin-bcm2837-video.patch") || exit 1
# the functions only: what follows this line of the report runs at once
sed '/^# what the kernel log saver kept/,$d; /^work=/,/^number=/d; /^case .*bootargs/d; /^export PATH/d' \
    "$tmp/nix/image/pi-report.sh" > "$tmp/functions.sh"

work=$tmp number=1
timeout() { shift; "$@"; }
clock=1400000000 flags=0
sysctl() {
	case $2 in
	*.arm_clock) echo $clock ;;
	*.arm_clock_max) echo 1400000000 ;;
	*.temperature) echo 48312 ;;
	*.throttled) echo $flags ;;
	*) echo "$bootargs" ;;
	esac
}
ifconfig() { :; }
uptime() { echo up; }
wifiutil() { [ "$1" != scan ] || { echo x >> "$tmp/scans"; cat "$tmp/wifi"; }; }
btutil() { cat "$tmp/bt"; }
. "$tmp/functions.sh"

fail() { echo "FAIL: $1"; cat "$tmp/out"; exit 1; }
# what, log lines, expected Wi-Fi line, expected Bluetooth line
check() {
	printf '%b' "$2" > "$work/KERNEL.TXT"
	scan
	summary > "$tmp/out"
	grep -Eq "^Wi-Fi +$3" "$tmp/out" || fail "$1: Wi-Fi"
	grep -Eq "^Bluetooth +$4" "$tmp/out" || fail "$1: Bluetooth"
	echo "ok   $1"
}

up='BCM43430Wifi: firmware 7.45\nBCM43430Wifi: network interface attached\nBCM43430Bluetooth: up at 921600\n'
header='SSID                             BSSID             RSSI   CH  SECURITY'
echo '| "compatible" = <"raspberrypi,3-model-b-plus">' > "$work/IOREG.TXT"
: > "$work/PROCESSO.TXT"
echo "$header" > "$tmp/wifi"
echo "scan done, 0 devices" > "$tmp/bt"
check "drivers that failed" 'BCM43430Wifi: no firmware\nBCM43430Bluetooth: no answer\n' FALHOU FALHOU
check "radios up, nothing around" "$up" PRONTO PRONTO
{ echo "$header"; echo "Casa   aa:bb:cc:dd:ee:01  -40    6  WPA2"; echo "Vizinho aa:bb:cc:dd:ee:02  -70   11  open"; } > "$tmp/wifi"
{ echo "11:22:33:44:55:66  -50 dBm HID Alfa"; echo "scan done, 1 devices"; } > "$tmp/bt"
check "networks and devices found" "$up" 'OK +2 rede' 'OK +1 aparelho'
if grep -Eq 'Casa|Alfa' "$tmp/out"; then fail "names in the report"; fi
before=$(wc -l < "$tmp/scans")
check "no scan after it worked" "$up" 'OK +2 rede' 'OK +1 aparelho'
[ "$(wc -l < "$tmp/scans")" = "$before" ] || fail "scanned again"
networks= devices=
check "joined" "${up}BCM43430Wifi: joined\n" 'OK +conectado' 'OK +1 aparelho'
grep -Eq '^Partida +OK' "$tmp/out" || fail "complete start"
grep -Eq '^Velocidade +OK +1400 MHz' "$tmp/out" || fail "speed"
grep -Eq '^Temperatura +OK +48 graus' "$tmp/out" || fail "temperature"
grep -Eq '^Alimentação +OK' "$tmp/out" || fail "power"
clock=600000000 flags=$((0x50005))
summary > "$tmp/out"
grep -Eq '^Velocidade +FALHOU +600 MHz' "$tmp/out" || fail "slow processor"
grep -Eq '^Alimentação +FALHOU +a tensão' "$tmp/out" || fail "low voltage"
clock=1400000000 flags=0
echo "ok   speed, temperature and power"
bootargs="pdretry=1 bt=0 audio=0 vchiq=0 -v"
check "start without radios and sound" '' DESLIGADO DESLIGADO
grep -Eq '^Partida +REDUZIDA' "$tmp/out" || fail "reduced start"
[ "$(grep -Ec '^Som .*DESLIGADO' "$tmp/out")" = 2 ] || fail "sound of the reduced start"
bootargs=
echo '| "compatible" = <"raspberrypi,2-model-b-rev2">' > "$work/IOREG.TXT"
check "board without radio" '' 'NÃO SE APLICA' 'NÃO SE APLICA'

# the screen's lines: by the VideoCore, not yet confirmed, and the simple ways
screen() {
	printf '%b' "$2" > "$work/IOREG.TXT"
	summary > "$tmp/out"
	shift 2
	for line; do grep -Eq "$line" "$tmp/out" || fail "screen: $line"; done
}
display='+-o x  <class BCM2837Framebuffer, id 1>\n'
screen "accelerated" "$display"'"PiDisplayBuffers" = "2"\n"PiDisplayFlip" = "sim"\n"PiDisplayFlips" = 42\n"PiDisplayCursor" = "sim"\n"PiDisplayCursorMoves" = 7\n' \
	'^Tela +OK' '^Troca de quadros +OK .*42 trocas' '^Ponteiro do mouse +OK .*7 movimentos'
screen "in the emulator" "$display"'"PiDisplayBuffers" = "2"\n"PiDisplayFlip" = "a confirmar"\n"PiDisplayFlips" = 3\n"PiDisplayCursor" = "nao"\n"PiDisplayCursorWhy" = "no scaler"\n' \
	'^Troca de quadros +PRONTO' '^Ponteiro do mouse +REDUZIDA .*no scaler'
screen "one buffer" "$display"'"PiDisplayBuffers" = "1"\n"PiDisplayFlip" = "nao"\n' '^Troca de quadros +REDUZIDA'
screen "without the driver" '+-o x  <class IOGOPFramebuffer, id 1>\n' '^Tela +REDUZIDA'
screen "no screen" '' '^Tela +FALHOU'
echo "ok   screen lines"

# the video line: by the chip, by the processor with the reason, and what went wrong
sees() {
	video=$2 codec=$3
	summary > "$tmp/out"
	grep -Eq "^Vídeo H.264 +$4" "$tmp/out" || fail "video $1"
}
sees "by the chip" "video: chip ok pictures=90 different=0 missing=0 largest=1 chip_fps=113.4 cpu_fps=60.2" "" 'OK +pelo chip: 90 .*, 113 por segundo \(processador: 60\)'
sees "by the processor" "video: chip absent pictures=90 cpu_fps=60.2" "no VideoCore" 'REDUZIDA +pelo processador, 60 .*no VideoCore'
sees "wrong" "video: chip wrong pictures=90 different=4 missing=0 largest=77 chip_fps=113.4 cpu_fps=60.2" "" 'FALHOU +4 quadros diferentes \(até 77'
sees "short of the end" "video: chip short pictures=62 different=0 missing=28 largest=1 chip_fps=113.4 cpu_fps=60.2" "" 'REDUZIDA +pelo chip, mas faltaram 28'
sees "stopped" none "" 'FALHOU +o teste'
full() {
	video=$1
	summary > "$tmp/out"
	grep -Eq "^Vídeo em tela cheia +$2" "$tmp/out" || fail "full screen line: $1"
}
full "video: chip ok pictures=90 different=0 missing=0 largest=1 layer=90 chip_fps=113.4 cpu_fps=60.2" 'OK +pela camada do chip, 90 quadros'
full "video: chip ok pictures=90 different=0 missing=0 largest=1 layer=-1 chip_fps=113.4 cpu_fps=60.2" 'REDUZIDA +pela janela, a camada'
full "video: chip absent pictures=90 cpu_fps=60.2" 'REDUZIDA +pela janela, sem'
echo "ok   video line"

# nothing that says whose board it is reaches the card; what tells how the board works does
cat > "$tmp/raw" <<'EOF'
BCM43430Wifi: joined "Casa" (WPA2-PSK)
LAN7800Ethernet: MAC aa:bb:cc:dd:ee:01 from OTP
	ether aa:bb:cc:dd:ee:01
	inet 192.168.77.23 netmask 0xffffff00 broadcast 192.168.77.255
	inet6 fe80::1234:5678:9abc:def0%en0 prefixlen 64
address 10.77.1.23, router 2804:77:1::1:2
ssid: Casa
BCM2837Mailbox: board serial 0x00000000deadbeef
  | "USB Serial Number" = "DEADBEEF"
  | "USB Product Name" = "Teclado Alfa"
  | "idProduct" = 7777
  | "IOMACAddress" = <aabbccddee01>
  | "serial-number" = <3030646561646265656600>
  | +-o Teclado Alfa@14200000  <class IOUSBDevice, id 0x100000234, registered>
PDUSBHIDDevice: USB dead:beef interface 0 descriptor 65 bytes
BCM2837DWC2: device 3: dead:beef class 0, ep0 mps 8, full-speed (hub 1 port 2)
[IOUSBMassStorage] usbdisk0 init vendor=Alfa product=Alfa Casa blocks=8192 blksz=512
IOMediaBSDClient: start media=Alfa Casa Media whole=1 size=4194304 block=512
IOMediaBSDClient: media=Alfa Casa Media -> disk1 major=1 minor=3
IOMediaBSDClient: devfs not ready, scheduling node retry for media=Alfa Casa Media
/Users/alfa/Library /Volumes/ALFA/x alfa@exemplo.com
EOF
hide < "$tmp/raw" > "$tmp/out"
if grep -Eiq 'casa|alfa|aa:?bb:?cc|deadbeef|dead:beef|7777|\.77\.|:77:|77\.1|def0|30306465' "$tmp/out"; then fail "personal data on the card"; fi
cat > "$tmp/raw" <<'EOF'
BCM2837USBController: publishing IOUSBDevice 0424:7800 at address 2 (class 255)
BCM43430Wifi: firmware 7.45.234.4 (4ca95bb CY) FWID 01-996384e2
BCM2837DWC2: enumeration complete, 12:34:56
Darwin Kernel Version 25.5.0: xnu-12377.121.6~1/BCM2837
  | "IONameMatch" = "usb424,7800"
EOF
hide < "$tmp/raw" | cmp -s - "$tmp/raw" || { hide < "$tmp/raw" > "$tmp/out"; fail "the filter hides the diagnosis"; }
echo "ok   no personal data in the report"
