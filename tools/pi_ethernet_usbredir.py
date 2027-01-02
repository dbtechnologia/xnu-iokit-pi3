#!/usr/bin/env python3
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: NOASSERTION
"""The Pi's USB Ethernet chips for QEMU, which models neither.

QEMU's usb-redir device speaks the usbredir protocol over a socket; this is
the other end of it. It answers as the Ethernet function of the Pi 3B+
(LAN7800, 0424:7800) or of the Pi 2B and 3B (LAN9514, 0424:ec00): descriptors,
vendor register requests, internal PHY, and bulk frames with each chip's TX/RX
command words. Behind the "cable" is one host, 192.168.7.1, that answers ARP
and ping and hands out 192.168.7.2 over DHCP. With uplink=PATH the cable goes
to QEMU's own network instead, a "-netdev stream" on that UNIX socket.

A frame whose transfer is a multiple of the packet size and is not ended by a
zero-length packet runs into the next one, as on the real bus, and is reported.
With the chip's BIR bit set an idle bulk IN is held, which on the bus is a NAK;
the DWC2 of the Pi hangs when such a transfer is cut short, so that is reported
too. With BIR clear it gets an empty packet.

Not modelled: real USB timing, the interrupt endpoint, filters, checksums and
flow control.

    server = PiEthernet(path, "lan7800")    # listens; QEMU connects
    qemu ... -chardev socket,id=lan,path=PATH -device usb-redir,chardev=lan,port=1

Full speed (speed="full") is for a port of QEMU's own hub, which is no faster.
"""
import os
import socket
import struct
import sys
import threading
import time

HOST_MAC = bytes.fromhex("024c414e0001")
HOST_IP = bytes([192, 168, 7, 1])
GUEST_IP = bytes([192, 168, 7, 2])

# usbredirproto.h
HELLO, CONNECT, RESET, IFACE_INFO, EP_INFO = 0, 1, 3, 4, 5
SET_CONFIG, GET_CONFIG, CONFIG_STATUS = 6, 7, 8
SET_ALT, GET_ALT, ALT_STATUS = 9, 10, 11
START_INTR, STOP_INTR, INTR_STATUS = 15, 16, 17
CANCEL = 21
CONTROL, BULK = 100, 101
CAPS = 1 << 1 | 1 << 4 | 1 << 5     # device version, max packet size, 64-bit ids
OK, STALL = 0, 4

class Lan7800Registers:
    name, product, release = "lan7800", 0x7800, 0x0300
    preset = {0x000: 0x78000002, 0x014: 0x80, 0x024: 1 << 31, 0x044: 0xFF}
    id_rev, hw_cfg, lite_reset, pm_ctl = 0x000, 0x010, 2, 0x014
    e2p_cmd, data_port, burst_cap = 0x040, 0x024, 0x090
    mii_acc, mii_data = 0x120, 0x124
    bir = (0x080, 0x40)                             # USB_CFG0
    tx_on = ((0x108, 1), (0x0C4, 1 << 31))          # MAC_TX, FCT_TX_CTL
    rx_on = ((0x104, 1), (0x0C0, 1 << 31))          # MAC_RX, FCT_RX_CTL
    tx_length = 0xFFFFF

    @staticmethod
    def received(regs, frame):
        if not regs[0x104] & 0x10:                  # FCS_STRIP
            frame += bytes(4)                       # nothing checks its value
        return struct.pack("<IIH", len(frame), 0, 0) + frame


class Lan9514Registers:
    name, product, release = "lan9514", 0xEC00, 0x0200
    preset = {0x000: 0xEC000002, 0x034: 0xFF}
    id_rev, hw_cfg, lite_reset, pm_ctl = 0x000, 0x014, 8, 0x020
    e2p_cmd, data_port, burst_cap = 0x030, None, 0x038
    mii_acc, mii_data = 0x114, 0x118
    bir = (0x014, 0x1000)                           # HW_CFG
    tx_on = ((0x100, 8), (0x010, 4))                # MAC_CR, TX_CFG
    rx_on = ((0x100, 4),)
    tx_length = 0x7FF

    @staticmethod
    def received(regs, frame):
        return struct.pack("<I", len(frame) + 4 << 16) + frame + bytes(4)


CHIPS = {chip.name: chip for chip in (Lan7800Registers, Lan9514Registers)}


def checksum(data):
    if len(data) % 2:
        data += b"\0"
    total = sum(struct.unpack(f">{len(data) // 2}H", data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def ipv4(proto, src, dst, payload):
    head = struct.pack(">BBHHHBBH4s4s", 0x45, 0, 20 + len(payload), 0, 0, 64, proto, 0, src, dst)
    return head[:10] + struct.pack(">H", checksum(head)) + head[12:] + payload


class PiEthernet:
    def __init__(self, path, chip="lan7800", speed="high", uplink=None):
        self.chip = CHIPS[chip]
        self.speed, self.mps = (2, 512) if speed == "high" else (1, 64)
        self.device = struct.pack("<BBHBBBBHHHBBBB", 18, 1, 0x0200, 255, 0, 255, 64,
                                  0x0424, self.chip.product, self.chip.release, 0, 0, 0, 1)
        self.configuration = (
            struct.pack("<BBHBBBBB", 9, 2, 39, 1, 1, 0, 0xE0, 1)
            + struct.pack("<BBBBBBBBB", 9, 4, 0, 0, 3, 255, 0, 255, 0)
            + struct.pack("<BBBBHB", 7, 5, 0x81, 2, self.mps, 0)
            + struct.pack("<BBBBHB", 7, 5, 0x02, 2, self.mps, 0)
            + struct.pack("<BBBBHB", 7, 5, 0x83, 3, 16, 4))
        self.held = []              # idle bulk INs, while BIR is set
        self.errors = []        # things no correct driver does
        self.counts = {"tx": 0, "rx": 0, "arp": 0, "ping": 0, "dhcp": 0, "zlp": 0, "polls": 0}
        self.longest = 0
        self.regs = dict(self.chip.preset)
        self.phy = {0: 0x1140, 1: 0x796D, 2: 0x0007, 3: 0xC132, 4: 0x01E1, 5: 0xC5E1, 10: 0x7C00}
        self.frames = []
        self.sent = b""             # bulk OUT packets of a transfer not ended yet
        self.pending = None         # what is left of the bulk IN transfer being read
        self.config = 0
        self.wide_ids = False
        self.lock = threading.Lock()    # the two ends, USB and uplink
        self.uplink = None
        if uplink:
            self.outside = socket.socket(socket.AF_UNIX)
            self.outside.bind(uplink)
            self.outside.listen(1)
            threading.Thread(target=self.incoming, daemon=True).start()
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(path)
        self.listener.listen(1)
        threading.Thread(target=self.serve, daemon=True).start()

    # ---------------------------------------------------------- usbredir

    def serve(self):
        try:
            self.sock, _ = self.listener.accept()
            self.send(HELLO, 0, self.chip.name.encode().ljust(64, b"\0") + struct.pack("<I", CAPS))
            while True:
                kind, length = struct.unpack("<II", self.recv(8))
                ident = struct.unpack("<Q", self.recv(8))[0] if self.wide_ids \
                    else struct.unpack("<I", self.recv(4))[0]
                data = self.recv(length)
                with self.lock:
                    self.packet(kind, ident, data)
        except (EOFError, ConnectionError):
            pass
        except Exception as error:      # a dead thread must not look like silence
            self.errors.append(f"emulator failed: {error!r}")
            raise

    def incoming(self):
        """Frames from the uplink, each behind its length."""
        self.uplink, _ = self.outside.accept()
        try:
            while True:
                frame = self.recv(struct.unpack(">I", self.recv(4, self.uplink))[0], self.uplink)
                with self.lock:
                    if len(self.frames) < 512:      # a full chip drops them, and TCP sends again
                        self.frames.append(frame)
                    self.feed()
        except (EOFError, ConnectionError):
            pass

    def recv(self, size, sock=None):
        data = b""
        while len(data) < size:
            part = (sock or self.sock).recv(size - len(data))
            if not part:
                raise EOFError
            data += part
        return data

    def send(self, kind, ident, payload):
        self.sock.sendall(struct.pack("<IIQ" if self.wide_ids else "<III",
                                      kind, len(payload), ident) + payload)

    def describe(self):
        kinds, intervals, sizes = [255] * 32, [0] * 32, [0] * 32
        for slot, kind, interval, size in ((0, 0, 0, 64), (16, 0, 0, 64), (2, 2, 0, self.mps),
                                           (17, 2, 0, self.mps), (19, 3, 4, 16)):
            kinds[slot], intervals[slot], sizes[slot] = kind, interval, size
        self.send(IFACE_INFO, 0, struct.pack("<I", 1) + bytes(32)
                  + bytes([255]) + bytes(31) + bytes(32) + bytes([255]) + bytes(31))
        self.send(EP_INFO, 0, bytes(kinds) + bytes(intervals) + bytes(32)
                  + struct.pack("<32H", *sizes))

    def packet(self, kind, ident, data):
        if kind == HELLO:
            peer = struct.unpack("<I", data[64:68])[0] if len(data) >= 68 else 0
            self.wide_ids = bool(peer & 1 << 5)
            self.describe()
            self.send(CONNECT, 0, struct.pack(
                "<BBBBHHH", self.speed, 255, 0, 255, 0x0424, self.chip.product, self.chip.release))
        elif kind == SET_CONFIG:
            self.config = data[0]
            self.describe()
            self.send(CONFIG_STATUS, ident, bytes([OK, self.config]))
        elif kind == GET_CONFIG:
            self.send(CONFIG_STATUS, ident, bytes([OK, self.config]))
        elif kind == SET_ALT:
            self.send(ALT_STATUS, ident, bytes([OK, data[0], data[1]]))
        elif kind == GET_ALT:
            self.send(ALT_STATUS, ident, bytes([OK, data[0], 0]))
        elif kind == START_INTR:
            self.send(INTR_STATUS, ident, bytes([OK, data[0]]))
        elif kind == CONTROL:
            self.control(ident, data)
        elif kind == BULK:
            self.bulk(ident, data)
        elif kind == CANCEL:
            if any(held[0] == ident for held in self.held):
                self.errors.append("a NAKed bulk IN was cut short: the Pi's DWC2 hangs on that")
                self.held = [held for held in self.held if held[0] != ident]

    def control(self, ident, data):
        endpoint, request, kind, _, value, index, length = struct.unpack("<BBBBHHH", data[:10])
        body, reply, status = data[10:], b"", OK
        if kind == 0xC0 and request == 0xA1 and length == 4:
            reply = struct.pack("<I", self.read(index))
        elif kind == 0x40 and request == 0xA0 and length == 4:
            self.write(index, struct.unpack("<I", body)[0])
        elif kind == 0x80 and request == 6 and value == 0x0100:
            reply = self.device
        elif kind == 0x80 and request == 6 and value == 0x0200:
            reply = self.configuration
        elif kind & 0x60 == 0 and request in (0, 1, 3):
            reply = bytes(2) if kind & 0x80 else b""
        else:
            status = STALL
        reply = reply[:length]
        self.send(CONTROL, ident, struct.pack(
            "<BBBBHHH", endpoint, request, kind, status, value, index,
            len(reply) if kind & 0x80 else length) + reply)

    def bulk(self, ident, data):
        endpoint, _, length, stream = struct.unpack("<BBHI", data[:8])
        if endpoint & 0x80:
            self.counts["polls"] += 1
            self.held.append((ident, endpoint, length, stream))
            self.feed()
        else:
            self.sent += data[8:]
            if (len(data) - 8) % self.mps or len(data) == 8:     # a short packet ends the transfer
                self.counts["zlp"] += len(data) == 8
                whole, self.sent = self.sent, b""
                self.transmit(whole)
            self.send(BULK, ident, struct.pack("<BBHI", endpoint, OK, length, stream))
            self.feed()                 # it may have been a question

    def feed(self):
        register, bit = self.chip.bir
        while self.held:
            ident, endpoint, length, stream = self.held[0]
            reply = self.receive(length)
            if not reply and self.regs.get(register, 0) & bit:
                return                  # NAK
            self.held.pop(0)
            self.send(BULK, ident, struct.pack("<BBHI", endpoint, OK, len(reply), stream) + reply)

    # -------------------------------------------------------------- chip

    def read(self, reg):
        return self.regs.get(reg, 0)

    def write(self, reg, value):
        chip = self.chip
        if reg == chip.hw_cfg:
            value &= ~chip.lite_reset       # done at once
        elif reg == chip.pm_ctl:
            value = value & ~0x10 | 0x80    # PHY reset likewise, and the chip is READY
        elif reg == chip.data_port:
            value |= 1 << 31                # ready
        elif reg == chip.e2p_cmd:
            value &= ~(1 << 31)             # no EEPROM: its data stays 0xff
        elif reg == chip.mii_acc and value & 1:
            phy, number = value >> 11 & 31, value >> 6 & 31
            if value & 2:
                data = self.regs.get(chip.mii_data, 0) & 0xFFFF
                self.phy[number] = data & 0x7DFF if number == 0 else data
            else:
                self.regs[chip.mii_data] = self.phy.get(number, 0) if phy == 1 else 0xFFFF
            value &= ~1
        elif reg == chip.id_rev:
            return
        self.regs[reg] = value

    def enabled(self, switches):
        return all(self.regs.get(reg, 0) & bit for reg, bit in switches)

    def transmit(self, data):
        """One bulk OUT transfer: TX_CMD_A, TX_CMD_B, frame."""
        if len(data) < 8 + 14:
            self.errors.append(f"bulk OUT of {len(data)} bytes holds no frame")
            return
        length = struct.unpack("<I", data[:4])[0] & self.chip.tx_length
        if length != len(data) - 8:
            self.errors.append(f"TX_CMD_A says {length} bytes, the transfer carries {len(data) - 8}")
            return
        if self.enabled(self.chip.tx_on):
            self.counts["tx"] += 1
            self.longest = max(self.longest, length)
            self.wire(data[8:])

    def receive(self, length):
        """The host controller asks packet by packet; a short one ends the transfer."""
        if self.pending is None:
            self.pending = self.burst()
        reply, self.pending = self.pending[:length], self.pending[length:]
        if len(reply) % self.mps or not reply:
            self.pending = None
        return reply

    def burst(self):
        """One bulk IN transfer: frames, each behind its RX command words."""
        if not self.enabled(self.chip.rx_on):
            return b""
        cap = self.regs.get(self.chip.burst_cap, 0) * self.mps
        out = b""
        while self.frames:
            piece = self.chip.received(self.regs, self.frames[0].ljust(60, b"\0"))
            start = -len(out) % 4
            if len(out) + start + len(piece) > cap:
                break
            out += bytes(start) + piece
            self.frames.pop(0)
            self.counts["rx"] += 1
        return out

    # --------------------------------------------------- the other host

    def wire(self, frame):
        if self.uplink:
            self.uplink.sendall(struct.pack(">I", len(frame)) + frame)
            return
        source, kind, body = frame[6:12], frame[12:14], frame[14:]
        if kind == b"\x08\x06" and body[6:8] == b"\0\x01" and body[24:28] == HOST_IP:
            self.counts["arp"] += 1
            self.reply(source, kind, body[:6] + b"\0\x02" + HOST_MAC + HOST_IP + body[8:18])
        elif kind == b"\x08\x00":
            size, header = struct.unpack(">H", body[2:4])[0], (body[0] & 15) * 4
            payload = body[header:size]
            if body[9] == 1 and body[16:20] == HOST_IP and payload[0] == 8:
                if checksum(payload):
                    self.errors.append("ICMP payload arrived corrupted")
                    return
                self.counts["ping"] += 1
                echo = b"\0\0\0\0" + payload[4:]
                echo = echo[:2] + struct.pack(">H", checksum(echo)) + echo[4:]
                self.reply(source, kind, ipv4(1, HOST_IP, body[12:16], echo))
            elif body[9] == 17 and payload[2:4] == b"\0\x43":
                self.dhcp(source, payload[8:])

    def reply(self, target, kind, body):
        self.frames.append(target + HOST_MAC + kind + body)

    def dhcp(self, source, request):
        options, at, asked = request[240:], 0, None
        while at < len(options) and options[at] != 255:
            if options[at] == 0:
                at += 1
                continue
            if options[at] == 53:
                asked = options[at + 2]
            at += 2 + options[at + 1]
        if asked not in (1, 3):
            return
        self.counts["dhcp"] += 1
        answer = (bytes([2, 1, 6, 0]) + request[4:8] + bytes(8) + GUEST_IP + HOST_IP + bytes(4)
                  + request[28:44] + bytes(192) + b"\x63\x82\x53\x63"
                  + bytes([53, 1, 2 if asked == 1 else 5, 54, 4]) + HOST_IP
                  + bytes([51, 4, 0, 0, 14, 16, 1, 4, 255, 255, 255, 0, 3, 4]) + HOST_IP + b"\xff")
        udp = struct.pack(">HHHH", 67, 68, 8 + len(answer), 0) + answer
        self.frames.append(b"\xff" * 6 + HOST_MAC + b"\x08\x00"
                           + ipv4(17, HOST_IP, b"\xff" * 4, udp))


if __name__ == "__main__":
    if os.path.exists(sys.argv[1]):
        os.unlink(sys.argv[1])
    chip = PiEthernet(*sys.argv[1:])
    while True:
        time.sleep(2)
        print(chip.counts, "longest", chip.longest, chip.errors, flush=True)
