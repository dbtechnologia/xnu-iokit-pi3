#!/bin/sh
# prova.sh PENDRIVE ETAPA - roda dentro da placa (ou do emulador): instala e usa cada programa como uma pessoa faria
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
# Cada linha "PROVA nome certo" é um item; "ERRADO" traz a saída do que falhou.
pen=$1; s=/tmp/prova; mkdir -p $s; cd $s || exit 1
v() { nome=$1; shift; if "$@" > $s/saida 2>&1; then echo "PROVA $nome certo"; else echo "PROVA $nome ERRADO"; tail -20 $s/saida; fi; }
tem() { t=$1; shift; "$@" > $s/s2 2>&1; r=$?; cat $s/s2; [ $r = 0 ] && grep -q -- "$t" $s/s2; }
sem() { ! "$@"; }

rede() { # o servidor do teste no lugar do github.com, com a chave e o certificado dele
  sudo sh -c "cat $pen/ca.pem >> /etc/ssl/cert.pem; echo '10.0.2.100 github.com' >> /etc/hosts; cp $pen/chave.pub /usr/share/pacote/chave.pub"
}
guardar() {
  rm -rf r; git init -q r && cd r && echo um > a && git add a &&
    git -c user.name=teste -c user.email=teste@localhost commit -qm primeiro; x=$?; cd ..; return $x
}
editar() { echo aaa > t && vim -es -u NONE -c 's/aaa/bbb/' -c wq t; tem bbb cat t; }
sqlite() { python3 -c "
import ssl, sqlite3, hashlib, json, lzma, sys
c = sqlite3.connect(':memory:'); c.execute('create table t(a)'); c.execute('insert into t values (42)')
assert c.execute('select a from t').fetchone() == (42,)
assert hashlib.sha256(b'a').hexdigest().startswith('ca978112')
print(sys.version)"; }
baixar() { curl -sfL https://github.com/dbtechnologia/PureDarwinXmas2026PI/releases/download/pacotes/indice -o i && tem '^fim$' cat i; }
chave() { rm -f k k.pub; ssh-keygen -q -t ed25519 -N '' -C teste -f k && ssh-keygen -l -f k; }
copiar() { cp "$pen/linux/$1" "$s/$1" && chmod 755 "$s/$1"; }
soma() { copiar hello; a=$(linux ./busybox sha256sum hello) && b=$(shasum -a 256 hello 2>/dev/null || python3 -c "import hashlib;print(hashlib.sha256(open('hello','rb').read()).hexdigest())") && [ "${a%% *}" = "${b%% *}" ]; }
brk() { sudo dmesg > d; sem grep -q 'User BRK' d; }

usar() {
  v nano nano --version
  v less less --version
  v htop htop --version
  v vim editar
  v git guardar
  v git-log tem primeiro git -C r log --oneline
  v openssh ssh -V
  v openssh-chave chave
  v python sqlite
  v pip tem pip python3 -m pip --version
  v linux-hello tem 'Hello, world' linux ./hello
  v linux-tree tem 'directories' linux ./tree -L 1 /opt
  v linux-busybox tem Linux linux ./busybox uname -a
  v linux-soma soma
  v sem-avisos brk
}

case $2 in
1)
  v caminho sh -c 'case :$PATH: in *:/opt/puredarwin/bin:*) ;; *) echo $PATH; exit 1 ;; esac'
  v buscar tem python pacote buscar
  v pendrive tem instalando pacote instalar "$pen"/nano-*.pkg
  rede
  v atualizar tem 'Tudo em dia' pacote atualizar
  v assinatura sudo test -s /var/db/pacote/indice
  v instalar-tudo tem Pronto pacote instalar git htop vim curl openssh python linux
  v curl baixar
  for p in hello tree busybox; do copiar $p; done
  usar
  v remover pacote remover htop
  v removido sem test -e /opt/puredarwin/bin/htop
  v reinstalar tem Pronto pacote instalar htop
  sync ;;
2)
  v listar tem python pacote listar
  for p in hello tree busybox; do copiar $p; done
  usar
  v remover-tudo pacote remover git less nano htop vim curl openssh python linux
  v tudo-removido sem test -e /opt/puredarwin
  sync ;;
esac
echo "PROVA fim"
