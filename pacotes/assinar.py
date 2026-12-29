#!/usr/bin/env python3
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
"""assinar.py INDICE ASSINATURA CHAVE_PUBLICA - assina o índice com ed25519.

A chave vem do texto secreto PACOTE_CHAVE (um segredo do repositório, com 40 letras ou mais): o scrypt dele dá a
semente. O texto nunca é escrito em lugar nenhum; a chave pública, que vai na imagem, sai em hexadecimal.
"""
import hashlib, os, subprocess, sys, tempfile

segredo = os.environ["PACOTE_CHAVE"].strip().encode()
if len(segredo) < 40:
    sys.exit("erro: PACOTE_CHAVE precisa ter 40 letras ou mais")
semente = hashlib.scrypt(segredo, salt=b"pacote puredarwin rpi 1", n=1 << 17, r=8, p=1, maxmem=1 << 28, dklen=32)
der = bytes.fromhex("302e020100300506032b657004220420") + semente
with tempfile.TemporaryDirectory(dir="/dev/shm" if os.path.isdir("/dev/shm") else None) as d:
    chave = os.path.join(d, "k")
    with open(os.open(chave, os.O_WRONLY | os.O_CREAT, 0o600), "wb") as f:
        f.write(der)
    base = ["openssl", "pkeyutl", "-sign", "-rawin", "-keyform", "DER", "-inkey", chave]
    subprocess.run(base + ["-in", sys.argv[1], "-out", sys.argv[2]], check=True)
    pub = subprocess.run(["openssl", "pkey", "-inform", "DER", "-in", chave, "-pubout", "-outform", "DER"],
                         check=True, capture_output=True).stdout[-32:]
open(sys.argv[3], "w").write(pub.hex() + "\n")
