#!/usr/bin/env python3
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
"""The package manager test of qemu_boot_test.py (--test packages, docs/pacotes.md).

Runs pacotes/prova.sh in the guest: one package from a USB stick, all the others over the board's Ethernet
chip and TLS from a server here that stands for github.com, every program used, a reboot, everything removed.
The card is larger than the image: the root partition must fill it, and the file system must be sound at the end.
"""
import http.server
import os
import re
import shutil
import ssl
import subprocess
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
PACOTES = os.path.join(os.path.dirname(HERE), "pacotes")
CARD = 8 << 30


class Server(http.server.BaseHTTPRequestHandler):
    """The release's files, behind a redirect as on GitHub."""
    folder = ""

    def do_GET(self):
        name = os.path.basename(self.path)
        path = os.path.join(self.folder, name)
        if not re.fullmatch(r"[\w.+-]+", name) or not os.path.isfile(path):
            self.send_error(404)
        elif self.path.startswith("/dbtechnologia/PureDarwinXmas2026PI/releases/download/pacotes/"):
            self.send_response(302)
            self.send_header("Location", "https://github.com/objetos/" + name)
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            self.send_response(200)
            self.send_header("Content-Length", str(os.path.getsize(path)))
            self.end_headers()
            with open(path, "rb") as file:
                shutil.copyfileobj(file, self.wfile)

    def log_message(self, *_):
        pass


def prepare(packages, tmp):
    """The server and the stick. Returns the stick's image and the network's QEMU arguments."""
    www = os.path.join(tmp, "www")
    os.mkdir(www)
    stick = os.path.join(tmp, "pen")
    shutil.copytree(os.path.join(packages, "linux"), os.path.join(stick, "linux"), ignore=shutil.ignore_patterns("*.deb"))
    for name in os.listdir(packages):
        if name.endswith(".pkg"):
            os.symlink(os.path.abspath(os.path.join(packages, name)), os.path.join(www, name))
            if name.startswith("nano-"):
                shutil.copy(os.path.join(packages, name), stick)
    # A newer list, signed with a key of this test only.
    with open(os.path.join(packages, "indice"), encoding="utf-8") as file:
        first, rest = file.read().split("\n", 1)
    with open(os.path.join(www, "indice"), "w", encoding="utf-8") as file:
        file.write(f"pacotes\t1\t{int(first.split()[2]) + 1000}\n{rest}")
    subprocess.run(["python3", os.path.join(PACOTES, "assinar.py"), "indice", "indice.ass", os.path.join(stick, "chave.pub")],
                   cwd=www, check=True, env={**os.environ, "PACOTE_CHAVE": "a key of the emulator test that signs nothing else"})
    shutil.copy(os.path.join(PACOTES, "prova.sh"), stick)
    key = os.path.join(tmp, "key.pem")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                    "-keyout", key, "-out", os.path.join(stick, "ca.pem"), "-subj", "/CN=github.com", "-days", "9000",
                    "-addext", "subjectAltName=DNS:github.com"], check=True, capture_output=True)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(os.path.join(stick, "ca.pem"), key)
    Server.folder = www
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
    # the handshake in the connection's own thread
    server.socket = tls.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    image = os.path.join(tmp, "pen.img")
    subprocess.run(["truncate", "-s", "64M", image], check=True)
    subprocess.run(["mformat", "-i", image, "-F", "-v", "PACOTES", "::"], check=True)
    subprocess.run(["mcopy", "-s", "-i", image, *(os.path.join(stick, name) for name in os.listdir(stick)), "::"], check=True)
    network = ["-netdev", f"user,id=net,restrict=on,guestfwd=tcp:10.0.2.100:443-cmd:nc 127.0.0.1 {server.server_address[1]}",
               "-netdev", "hubport,id=hub0,hubid=0,netdev=net",
               "-netdev", f"stream,id=cable,server=off,addr.type=unix,addr.path={tmp}/cable",
               "-netdev", "hubport,id=hub1,hubid=0,netdev=cable"]
    return image, network


def prove(guest, stage, timeout):
    """prova.sh in the guest, from the stick. Nobody is logged in at the screen, so nothing mounts it by itself."""
    guest.run("USB stick mounted", "until [ -e /dev/disk1 ]; do sleep 1; done; mkdir -p /tmp/pen; "
              "sudo mount -t msdos /dev/disk1 /tmp/pen; ls /tmp/pen", b"prova.sh", timeout)
    guest.type(f"sh /tmp/pen/prova.sh /tmp/pen {stage}")
    wrong = []
    while True:
        match = guest.wait(f"stage {stage}", re.compile(rb"\nPROVA (\S+)(?: (certo|ERRADO))?\r*\n"), timeout)
        name = match.group(1).decode()
        if name == "fim":
            break
        guest.mark -= 1     # the end of this line is the start of the next
        print(f"     {name}: {match.group(2).decode()}", flush=True)
        if match.group(2) != b"certo":
            wrong.append(name)
            guest.idle(2)
            print(guest.log[match.end():].decode("utf-8", "replace"), flush=True)
    if wrong:
        raise guest.failure(f"stage {stage}: {', '.join(wrong)}")


def test(guest, args, boot_to_shell, started):
    timeout = args.timeout
    boot_to_shell(guest, timeout)
    root = re.compile(rb"\n\S+ +(\d+) +\d+ +\d+ +\d+%[^\n]* /\r*\n")  # df calls the disk "root_device"
    size = int(guest.run("root partition's size", "df -k /", root).group(1))
    print(f"     root file system: {size >> 10} MiB of a card of {CARD >> 20} MiB", flush=True)
    if size < (CARD >> 10) * 0.93:
        raise guest.failure("the root file system did not grow to the end of the card")
    guest.run("DHCP address on en0", "until ifconfig en0 | grep -q 'inet '; do sleep 1; done; ifconfig en0",
              b"inet 10.0.2.", timeout)
    prove(guest, 1, 3 * timeout)
    guest.until("start finished", lambda: not started(guest), timeout)
    guest.type("sudo reboot")
    guest.wait("reboot requested", b"MACH Reboot", 600)
    boot_to_shell(guest, timeout)
    prove(guest, 2, 3 * timeout)
    guest.until("start finished again", lambda: not started(guest), timeout)
    # The third start only stops the system: what the card holds then is what a computer reads.
    guest.type("sudo reboot")
    guest.wait("last writes", b"MACH Reboot", 600)
    guest.monitor("stop")
    check = subprocess.run(["sgdisk", "-v", guest.card], capture_output=True, text=True)
    if "No problems found" not in check.stdout:
        raise guest.failure(f"partition table: {check.stdout}{check.stderr}")
    table = subprocess.run(["sgdisk", "-i", "2", guest.card], check=True, capture_output=True, text=True).stdout
    start = int(re.search(r"First sector: (\d+)", table).group(1))
    check = subprocess.run(["e2fsck", "-fn", f"{guest.card}?offset={start * 512}"], capture_output=True, text=True)
    if check.returncode or re.search(r"(?i)fix\?|differ", check.stdout):
        raise guest.failure(f"file system: {check.stdout[-3000:]}{check.stderr[-500:]}")
    print("ok   partition table and file system sound", flush=True)
    guest.monitor("cont")
