#!/usr/bin/env python3
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
"""Faz os pacotes .pkg e o índice do gerenciador "pacote".

  empacotar.py pkg  --nome nano --versao 9.1 --raiz PASTA --saida nano.pkg
  empacotar.py indice --lista pacotes.json --pasta PASTA --url URL --serie N --saida indice

O .pkg é o pacote plano que o installer do PureDarwin já abre: um xar com PackageInfo e Payload
(cpio odc dentro de xz). O mesmo conteúdo dá sempre o mesmo arquivo: sem datas, dono sempre root.
"""
import argparse, hashlib, json, lzma, os, stat, struct, sys, zlib
from xml.sax.saxutils import escape, quoteattr

ID = "org.puredarwin.pacote."
PREFIXO = "opt/puredarwin"


def cpio(raiz):
    out = []

    def item(nome, modo, dados, ino):
        n = nome.encode() + b"\0"
        out.append(b"070707" + b"%06o%06o%06o%06o%06o%06o%06o%011o%06o%011o" % (
            0, ino & 0o777777, modo, 0, 0, 1, 0, 1, len(n), len(dados)) + n + dados)

    nomes = []
    for pasta, subs, arquivos in os.walk(raiz):
        subs.sort()
        nomes += [os.path.relpath(os.path.join(pasta, x), raiz) for x in subs + arquivos]
    for i, nome in enumerate(sorted(set(nomes)), 1):
        # nada de um pacote sai da pasta própria, é o que deixa a remoção segura
        if nome != "opt" and nome != PREFIXO and not nome.startswith(PREFIXO + "/"):
            sys.exit(f"erro: {nome} está fora de /{PREFIXO}")
        if "\n" in nome:
            sys.exit(f"erro: nome de arquivo com quebra de linha: {nome!r}")
        cam = os.path.join(raiz, nome)
        st = os.lstat(cam)
        if stat.S_ISDIR(st.st_mode):
            item(nome, stat.S_IFDIR | 0o755, b"", i)
        elif stat.S_ISLNK(st.st_mode):
            item(nome, stat.S_IFLNK | 0o755, os.readlink(cam).encode(), i)
        elif stat.S_ISREG(st.st_mode):
            item(nome, stat.S_IFREG | (0o755 if st.st_mode & 0o111 else 0o644), open(cam, "rb").read(), i)
        else:
            sys.exit(f"erro: {nome} não é arquivo, pasta nem ligação")
    item("TRAILER!!!", 0, b"", 0)
    return b"".join(out)


def xar(arquivos):
    toc, monte = [], bytearray(20)          # o começo do monte é a soma do índice do xar
    for i, (nome, dados, tamanho) in enumerate(arquivos, 1):
        soma = hashlib.sha1(dados).hexdigest()
        toc.append(f'<file id="{i}"><name>{escape(nome)}</name><type>file</type><mode>0644</mode><data>'
                   f"<offset>{len(monte)}</offset><size>{len(dados)}</size><length>{len(dados)}</length>"
                   f'<encoding style="application/octet-stream"/><archived-checksum style="sha1">{soma}</archived-checksum>'
                   f'<extracted-checksum style="sha1">{soma}</extracted-checksum></data></file>')
        monte += dados
    xml = ('<?xml version="1.0" encoding="UTF-8"?>\n<xar><toc><checksum style="sha1"><offset>0</offset><size>20</size>'
           "</checksum>" + "".join(toc) + "</toc></xar>").encode()
    comp = zlib.compress(xml, 9)
    monte[:20] = hashlib.sha1(comp).digest()
    return struct.pack(">4sHHQQI", b"xar!", 28, 1, len(comp), len(xml), 1) + comp + bytes(monte)


def pkg(a):
    carga = cpio(a.raiz)
    n = carga.count(b"070707")
    info = (f'<?xml version="1.0" encoding="utf-8"?>\n<pkg-info format-version="2" identifier={quoteattr(ID + a.nome)} '
            f'version={quoteattr(a.versao)} install-location="/" auth="root">\n'
            f'<payload numberOfFiles="{n}" installKBytes="{len(carga) // 1024}"/>\n</pkg-info>\n').encode()
    # um bloco pequeno de dicionário: a placa tem 1 GB, e descomprime isto na memória
    xz = lzma.compress(carga, check=lzma.CHECK_CRC32, filters=[
        {"id": lzma.FILTER_LZMA2, "preset": 9 | lzma.PRESET_EXTREME, "dict_size": 16 << 20}])
    dados = xar([("PackageInfo", info, len(info)), ("Payload", xz, len(carga))])
    with open(a.saida, "wb") as f:
        f.write(dados)
    print(f"{a.nome} {a.versao}: {len(dados)} bytes, {len(carga)} instalado")
    json.dump({"instalado": len(carga)}, open(a.saida + ".json", "w"))


def indice(a):
    linhas = [f"pacotes\t1\t{a.serie}"]
    for p in sorted(json.load(open(a.lista)), key=lambda p: p["nome"]):
        nome = f"{p['nome']}-{p['versao']}.pkg"
        dados = open(os.path.join(a.pasta, nome), "rb").read()
        inst = json.load(open(os.path.join(a.pasta, nome + ".json")))["instalado"]
        campos = [p["nome"], p["versao"], str(len(dados)), str(inst), hashlib.sha256(dados).hexdigest(),
                  a.url.rstrip("/") + "/" + nome, ",".join(p.get("precisa", [])) or "-", p["licenca"], p["descricao"]]
        if any("\t" in c or "\n" in c or not c for c in campos):
            sys.exit(f"erro: campo vazio ou com tabulação em {p['nome']}")
        linhas.append("\t".join(campos))
    linhas.append("fim")
    open(a.saida, "w").write("\n".join(linhas) + "\n")


ap = argparse.ArgumentParser()
s = ap.add_subparsers(required=True)
q = s.add_parser("pkg"); q.set_defaults(f=pkg)
for x in ("nome", "versao", "raiz", "saida"):
    q.add_argument("--" + x, required=True)
q = s.add_parser("indice"); q.set_defaults(f=indice)
for x in ("lista", "pasta", "url", "serie", "saida"):
    q.add_argument("--" + x, required=True)
a = ap.parse_args()
a.f(a)
