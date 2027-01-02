#!/usr/bin/env bash
# juntar.sh PASTA - o que o teste no emulador instala: os pacotes da lista da imagem e três programas de Linux
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
# Um arquivo que já está na PASTA com a soma certa não é baixado de novo.
set -euo pipefail
aqui=$(cd "$(dirname "$0")" && pwd); pasta=$1; mkdir -p "$pasta/linux"
confere() { echo "$1  $2" | sha256sum -c --quiet --status 2>/dev/null; }
pega() { # pega SOMA ARQUIVO URL
  confere "$1" "$2" || { curl -sfL --retry 5 -o "$2" "$3"; confere "$1" "$2" || { echo "erro: $3 veio diferente" >&2; exit 1; }; }
}
while IFS=$'\t' read -r nome _ _ _ soma url _; do
  case $nome in pacotes|fim) continue ;; esac
  pega "$soma" "$pasta/${url##*/}" "$url"
done < "$aqui/publicado/indice"
cp "$aqui/publicado/indice" "$pasta/indice"
while read -r soma f dentro nome; do
  pega "$soma" "$pasta/linux/${f##*/}" "http://ports.ubuntu.com/ubuntu-ports/pool/main/$f"
  dpkg-deb --fsys-tarfile "$pasta/linux/${f##*/}" | tar -xO "./$dentro" > "$pasta/linux/$nome"
done <<'LISTA'
56a75e65cc3fa5ef610ed8718fa5e77cf1a2737272c3bc447d83dc8701e712d7 h/hello/hello_2.10-3build1_arm64.deb usr/bin/hello hello
e2ccdbbb92be680eee132232b2da4a4955f2652e39798fde6831a3e9b78d584c t/tree/tree_2.1.1-2ubuntu3_arm64.deb usr/bin/tree tree
1a8c03948f99dfbb90efd93d9214418b416ac0737ed4c90938ebbcd645f10682 b/busybox/busybox-static_1.36.1-6ubuntu3_arm64.deb usr/bin/busybox busybox
LISTA
