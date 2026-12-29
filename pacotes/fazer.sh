#!/usr/bin/env bash
# fazer.sh PUREDARWIN SAIDA URL SERIE - compila os programas e faz os pacotes, o índice e as fontes
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
# PUREDARWIN é o checkout do commit fixado, limpo. Com PACOTE_CHAVE no ambiente, o índice sai assinado.
set -euo pipefail
aqui=$(cd "$(dirname "$0")" && pwd)
pd=$(cd "$1" && pwd) saida=$2 url=$3 serie=$4
commit=$(sed -n 's/^PD_COMMIT="${PD_COMMIT:-\([0-9a-f]*\)}"$/\1/p' "$aqui/../tools/build_puredarwin2026_rpi3_boot.sh")
[ -n "$commit" ]
mkdir -p "$saida"
tudo=$(nix build --extra-experimental-features 'nix-command flakes' --impure --no-link --print-out-paths -L \
  --expr "(import $aqui/programas.nix { puredarwin = \"git+file://$pd?rev=$commit&shallow=1\"; }).tudo")
python3 - "$aqui/pacotes.json" "$tudo/versoes.json" "$saida/lista.json" <<'PY'
import json, sys
lista, versoes = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
if {p["nome"] for p in lista} != set(versoes):
    sys.exit("erro: pacotes.json e programas.nix não têm os mesmos programas")
for p in lista:
    p["versao"] = f'{versoes[p["nome"]]}-{p["revisao"]}'
json.dump(lista, open(sys.argv[3], "w"))
PY
python3 -c 'import json,sys; [print(p["nome"], p["versao"]) for p in json.load(open(sys.argv[1]))]' "$saida/lista.json" |
while read -r nome versao; do
  python3 "$aqui/empacotar.py" pkg --nome "$nome" --versao "$versao" --raiz "$tudo/raizes/$nome" --saida "$saida/$nome-$versao.pkg"
  if [ -e "$tudo/fontes/$nome" ]; then
    f=$(readlink -f "$tudo/fontes/$nome")
    # uma fonte que veio como pasta (de um repositório) vira um tar sempre igual
    if [ -d "$f" ]; then
      tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 --transform "s,^\.,$nome-$versao," -C "$f" -cJf "$saida/fonte-$nome-$versao.tar.xz" .
    else
      case $f in *.tar.gz|*.tgz) x=tar.gz ;; *.tar.xz) x=tar.xz ;; *.tar.bz2) x=tar.bz2 ;; *) x=tar ;; esac
      cp "$f" "$saida/fonte-$nome-$versao.$x"
    fi
  fi
done
# as bibliotecas do Ubuntu que vão no pacote linux, com as fontes de onde ele as fez
versao=$(python3 -c 'import json,sys; print(next(p["versao"] for p in json.load(open(sys.argv[1])) if p["nome"]=="linux"))' "$saida/lista.json")
mkdir -p "$saida/ubuntu"
while read -r soma f; do
  curl -sfL --retry 3 -o "$saida/ubuntu/${f##*/}" "http://archive.ubuntu.com/ubuntu/pool/main/$f"
  echo "$soma  $saida/ubuntu/${f##*/}" | sha256sum -c --quiet
done < <(grep -v '^#' "$aqui/fontes-linux.txt")
tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 -C "$saida" -cf "$saida/fonte-linux-ubuntu-$versao.tar" ubuntu
# o que já foi publicado nunca muda: vale o arquivo de lá, que é o que as imagens existentes conhecem
if [ -n "${PACOTE_PUBLICADOS:-}" ]; then
  for f in "$saida"/*.pkg; do
    n=${f##*/}
    codigo=$(curl -sL --retry 3 -o "$f.la" -w '%{http_code}' "$PACOTE_PUBLICADOS/$n")
    case $codigo in
      200) mv "$f.la" "$f" ;;
      404) rm -f "$f.la" ;;
      *) echo "erro: $n: o servidor respondeu $codigo" >&2; exit 1 ;;
    esac
  done
fi
python3 "$aqui/empacotar.py" indice --lista "$saida/lista.json" --pasta "$saida" --url "$url" --serie "$serie" --saida "$saida/indice"
if [ -n "${PACOTE_CHAVE:-}" ]; then
  python3 "$aqui/assinar.py" "$saida/indice" "$saida/indice.ass" "$saida/chave.pub"
fi
