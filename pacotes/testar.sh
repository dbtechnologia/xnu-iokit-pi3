#!/usr/bin/env bash
# testar.sh PASTA PUREDARWIN - o gerenciador inteiro no computador, com os pacotes de fazer.sh em PASTA e o
# installer.c do PureDarwin compilado aqui. Servidor local, raiz numa pasta de teste.
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
set -euo pipefail
aqui=$(cd "$(dirname "$0")" && pwd); saida=$(cd "$1" && pwd); pd=$2
w=$(mktemp -d); trap 'kill $srv 2>/dev/null || true; rm -r "$w"' EXIT
export ASAN_OPTIONS=detect_leaks=0
cc -DPACOTE_TESTE -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined "$aqui/pacote.c" -o "$w/pacote" -lcurl -lcrypto
mkdir "$w/i"; cp "$pd"/src/Userspace/Argon/AppInstall/{installer,xar,decode}.c "$pd"/src/Userspace/Argon/AppInstall/{xar,decode}.h "$w/i"
sed -i "s,^#define RECEIPTS .*,#define RECEIPTS \"$w/r/var/db/receipts\"," "$w/i/installer.c"
sed -i "s,\"/var/db\" :,\"$w/r/var/db\" :," "$w/i/installer.c"
cc -D_GNU_SOURCE -w -O1 "$w/i/"*.c -o "$w/installer" -lz -lbz2 -llzma
mkdir -p "$w/r/usr/share/pacote" "$w/r/var/db" "$w/www"
export PACOTE_RAIZ=$w/r PACOTE_INSTALLER=$w/installer PACOTE_URL=http://127.0.0.1:8123/indice
(cd "$w/www" && exec python3 -m http.server -b 127.0.0.1 8123 >/dev/null 2>&1) & srv=$!
for i in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8123/ && break; sleep 0.1; done
ln -s "$saida"/*.pkg "$w/www/"
# a mesma lista, com os arquivos no servidor daqui
lista=$w/lista
sed 's,\thttps*://[^\t]*/,\thttp://127.0.0.1:8123/,' "$saida/indice" > "$lista"
cp "$lista" "$w/r/usr/share/pacote/indice"
# uma chave só deste teste
export PACOTE_CHAVE='chave do teste automatico, nao assina nada que saia daqui'
python3 "$aqui/assinar.py" "$lista" "$w/ass" "$w/r/usr/share/pacote/chave.pub"
P=$w/pacote; O=$w/r/opt/puredarwin
ok() { echo "ok: $1"; }
falha() { echo "FALHOU: $1"; exit 1; }
deve() { "$@" > "$w/s" 2>&1 || { cat "$w/s"; falha "$*"; }; }
nega() { local t=$1; shift; if "$@" > "$w/s" 2>&1; then falha "aceitou: $*"; fi; grep -q "$t" "$w/s" || { cat "$w/s"; falha "$* sem dizer: $t"; }; }
indice() { # indice SERIE SED : outra versão da lista, assinada
  sed -e "1s/\t[0-9]*$/\t$1/" -e "${2:-}" "$lista" > "$w/www/indice"
  python3 "$aqui/assinar.py" "$w/www/indice" "$w/www/indice.ass" "$w/chave"
}

deve $P buscar; [ "$(wc -l < "$w/s")" = "$(($(wc -l < "$lista") - 2))" ] || falha "buscar não mostrou tudo"
deve $P buscar editor; grep -q '^nano' "$w/s" && ! grep -q '^curl' "$w/s" || falha "busca por palavra"
nega Nenhum $P buscar xyzzy; ok busca
deve $P instalar git
for f in git less nano; do [ -x "$O/bin/$f" ] || falha "$f não ficou em /opt/puredarwin/bin"; done
[ -L "$O/libexec/git-core/git-log" ] || falha "as ligações do git"
[ ! -e "$w/r/var/db/pacote/andamento" ] && [ -z "$(ls "$w/r/var/db/pacote" | grep pkg)" ] || falha "sobras da instalação"
deve $P listar; [ "$(wc -l < "$w/s")" = 3 ] || falha listar
deve $P instalar git; grep -q 'já está' "$w/s"; ok "instalar com dependências"
nega 'precisa de less' $P remover less
deve $P remover git; [ ! -e "$O/bin/git" ] && [ -x "$O/bin/less" ] && [ ! -e "$O/libexec" ] || falha "remover git"
deve $P remover less nano; [ ! -e "$O/bin" ] || falha "sobrou $(find "$O" | head -3)"; ok remover
nega 'não conheço' $P instalar inexistente; nega 'não está instalado' $P remover nano; nega 'não está instalado' $P remover ../../etc
# pacote trocado no caminho
rm "$w/www/"less-*.pkg; head -c 1000 /dev/zero > "$w/www/$(basename "$saida"/less-*.pkg)"
nega 'não confere' $P instalar less; [ ! -e "$O/bin/less" ] || falha "instalou pacote trocado"
ln -sf "$saida"/less-*.pkg "$w/www/"; ok "pacote trocado é recusado"
# arquivo de pendrive
nega 'não consegui ler' $P instalar /nada.pkg
cp "$saida"/nano-*.pkg "$w/x.pkg"; deve $P instalar "$w/x.pkg"; [ -x "$O/bin/nano" ] && [ -e "$w/x.pkg" ] || falha "arquivo local"
echo >> "$w/x.pkg"; nega 'não é um pacote' $P instalar "$w/x.pkg"; ok "arquivo de pendrive"
# lista nova: versão que troca o nano, com um arquivo a menos
mkdir -p "$w/n/opt/puredarwin/bin"; echo novo > "$w/n/opt/puredarwin/bin/nano"; chmod 755 "$w/n/opt/puredarwin/bin/nano"
python3 "$aqui/empacotar.py" pkg --nome nano --versao 99-1 --raiz "$w/n" --saida "$w/www/nano-99-1.pkg" >/dev/null
sha=$(sha256sum "$w/www/nano-99-1.pkg" | cut -d' ' -f1); tam=$(stat -c %s "$w/www/nano-99-1.pkg")
nova="s,^nano\t[^\t]*\t[0-9]*\t[0-9]*\t[0-9a-f]*\t[^\t]*,nano\t99-1\t$tam\t2000\t$sha\thttp://127.0.0.1:8123/nano-99-1.pkg,"
indice 9 "$nova"; echo >> "$w/www/indice"
nega 'assinatura' $P atualizar; [ "$(cat "$O/bin/nano" | head -c4)" != novo ] || falha "usou lista sem assinatura certa"
indice 9 "$nova"; deve $P atualizar; [ "$(cat "$O/bin/nano")" = novo ] && [ ! -e "$O/share/nano" ] || falha "atualização"
deve $P atualizar; grep -q 'em dia' "$w/s"
indice 3; $P atualizar > "$w/s" 2>&1 || true; grep -q 'mais velha' "$w/s" || falha "aceitou lista velha"; ok "atualizar, assinatura e lista velha"
# lista guardada e alterada no cartão não vale: fica a da imagem
echo x >> "$w/r/var/db/pacote/indice"; deve $P info nano; ! grep -q '^nano 99' "$w/s" || falha "usou lista alterada"; rm "$w/r/var/db/pacote/indice"*
# sem rede
kill $srv; wait $srv 2>/dev/null || true; nega 'sem conexão' $P instalar htop; ok "sem rede"
# queda de energia: o installer para no meio
cat > "$w/meio" <<X
#!/bin/sh
"$w/installer" "\$@"; rm -f "$w/r/var/db/receipts/"*.vim.*; kill -9 \$PPID
X
chmod +x "$w/meio"; cp "$saida"/vim-*.pkg "$w/v.pkg"
PACOTE_INSTALLER=$w/meio $P instalar "$w/v.pkg" >/dev/null 2>&1 || true
[ "$(cat "$w/r/var/db/pacote/andamento")" = "instalar vim" ] || falha "não anotou o que estava fazendo"
(cd "$w/www" && exec python3 -m http.server -b 127.0.0.1 8123 >/dev/null 2>&1) & srv=$!
for i in $(seq 50); do curl -s -o /dev/null http://127.0.0.1:8123/ && break; sleep 0.1; done
deve $P atualizar; grep -q 'pela metade' "$w/s" || falha "não retomou"; deve $P listar; grep -q ^vim "$w/s" || falha "vim não terminou"
[ ! -e "$w/r/var/db/pacote/andamento" ]; ok "queda de energia no meio"
# todos, e tudo sai
deve $P instalar $(awk -F'\t' 'NF==9{print $1}' "$lista"); deve $P remover $(awk -F'\t' 'NF==9{print $1}' "$lista")
[ -z "$(find "$O" -mindepth 1 2>/dev/null)" ] || falha "sobrou: $(find "$O" -mindepth 1 | head)"; ok "todos instalam e somem sem deixar nada"
echo "PASSOU: gerenciador de programas"
