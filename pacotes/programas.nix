# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
# Os programas de terminal do gerenciador "pacote": as receitas do PureDarwin, com a pasta final
# /opt/puredarwin gravada nelas em vez de /usr, que é do sistema.
#   nix build --impure --expr 'import ./pacotes/programas.nix { puredarwin = "/caminho/PureDarwin"; }'
{ puredarwin
, system ? "x86_64-linux"
}:
let
  flake = builtins.getFlake (toString puredarwin);
  pd = flake.legacyPackages.${system}.pd.arm64;
  pkgs = import flake.inputs.nixpkgs { inherit system; };
  inherit (pkgs) lib;
  P = "/opt/puredarwin";

  # troca textos de uma etapa da receita e falha se o upstream os mudou
  troca = pares: texto:
    let faltam = lib.filter (p: builtins.replaceStrings [ p.de ] [ "" ] texto == texto) pares; in
    if faltam != [ ] then throw "receita do PureDarwin mudou, falta: ${builtins.unsafeDiscardStringContext (lib.head faltam).de}"
    else builtins.replaceStrings (map (p: p.de) pares) (map (p: p.para) pares) texto;
  t = de: para: { inherit de para; };
  prefixo = t "--prefix=/usr" "--prefix=${P}";

  # Quase toda receita passa CFLAGS sem -O, e o clang compila então sem otimizar nada (auditoria, 9.16). O compilador
  # daqui começa por -O2; uma opção da própria receita vem depois e vale mais
  compilador = pkgs.runCommand "pacote-toolchain-o2" { } ''
    mkdir -p $out/bin
    for f in ${pd.darwinCrossToolchain}/bin/*; do ln -s "$f" $out/bin/; done
    for c in clang clang++; do
      n=arm64-apple-darwin20.4-$c
      rm $out/bin/$n
      printf '%s\n' '#!${pkgs.runtimeShell}' "exec ${pd.darwinCrossToolchain}/bin/$n -O2 -fno-strict-aliasing \"\$@\"" > $out/bin/$n
      chmod 555 $out/bin/$n
    done
  '';
  # Os programas, e as bibliotecas que eles ligam dentro de si, feitos por ele. O resto do conjunto fica como está
  rapidos = [
    "nano" "less" "htop" "vim" "git" "curl" "openssh" "python"
    "zlib" "libffi" "bzip2" "xz" "sqlite" "libeditStatic" "ncurses" "openssl" "opensslThreads"
  ];
  # Estes quatro chegam prontos ao conjunto, com as bibliotecas já escolhidas
  feitos = f: let t = { darwinCrossToolchain = compilador; }; in {
    sqlite = pd.sqlite.override t;
    opensslThreads = pd.opensslThreads.override t;
    curl = pd.curl.override (t // { inherit (f) openssl zlib; });
    git = pd.git.override (t // { inherit (f) openssl zlib curl; });
  };
  pdRapido = pd.overrideScope (f: _: removeAttrs pd (rapidos ++ [ "callPackage" "newScope" "overrideScope" "packages" ])
    // { darwinCrossToolchain = compilador; } // feitos f);

  nano = pdRapido.nano.overrideAttrs (o: {
    configurePhase = troca [ (t "--prefix=$out" "--prefix=${P}") ] o.configurePhase;
    installPhase = troca [ (t "make install" "make install DESTDIR=$out") ] o.installPhase;
  });
  less = pdRapido.less.overrideAttrs (o: {
    configurePhase = troca [ prefixo ] o.configurePhase;
    installPhase = troca [ (t "$out/usr/" "$out${P}/") ] o.installPhase;
  });
  htop = pdRapido.htop.overrideAttrs (o: { configurePhase = troca [ prefixo ] o.configurePhase; });
  vim = pdRapido.vim.overrideAttrs (o: {
    configurePhase = troca [ prefixo ] o.configurePhase;
    installPhase = troca [ (t "$out/usr/" "$out${P}/") ] o.installPhase;
  });
  git = pdRapido.git.overrideAttrs (o:
    let mk = troca [ (t "prefix=/usr" "prefix=${P} INSTALL_SYMLINKS=YesPlease DEFAULT_EDITOR=nano") ]; in {
      buildPhase = mk o.buildPhase;
      installPhase = mk o.installPhase;
    });
  # a biblioteca continua a do sistema de receitas, aqui só o comando
  curl = pdRapido.curl.overrideAttrs (o: {
    configurePhase = troca [ (t "--prefix=$out" "--prefix=${P}") ] o.configurePhase;
    installPhase = "runHook preInstall\nmake install DESTDIR=$out\nrm -r $out${P}/lib $out${P}/include $out${P}/bin/curl-config\nrunHook postInstall\n";
  });
  # só o lado de quem conecta: ligar um servidor é uma escolha à parte, não efeito de instalar o ssh
  openssh = pdRapido.openssh.overrideAttrs (o: {
    configurePhase = troca [
      prefixo (t "--bindir=/bin" "--bindir=${P}/bin") (t "--sbindir=/sbin" "--sbindir=${P}/sbin")
      (t "--libexecdir=/libexec" "--libexecdir=${P}/libexec") (t "--sysconfdir=/etc/ssh" "--sysconfdir=${P}/etc/ssh")
    ] o.configurePhase;
    installPhase = ''
      runHook preInstall
      make install-nokeys DESTDIR=$out STRIP_OPT=
      r=$out${P}
      rm -rf $r/sbin $r/etc/ssh/sshd_config $r/etc/ssh/moduli $out/var
      rm -f $r/libexec/sshd-session $r/libexec/sshd-auth $r/libexec/sftp-server
      find $r/share/man \( -name 'sshd*' -o -name 'sftp-server*' -o -name 'moduli*' \) -delete
      find $r -type d -empty -delete
      runHook postInstall
    '';
  });
  python = pdRapido.python.overrideAttrs (o: {
    configurePhase = troca [ prefixo ] o.configurePhase;
    installPhase = troca [ (t "$out/usr/" "$out${P}/") (t "#!/usr/bin/python3" "#!${P}/bin/python3") ] o.installPhase + ''
      # o que só serve para compilar extensões contra um Python estático
      rm -rf $out${P}/lib/python3.*/config-3.* $out${P}/lib/libpython3.*.a
    '';
  });

  # Programas de Linux arm64: o elftrans do PureDarwin, que traduz as chamadas de sistema do Linux para as do
  # Darwin, com a glibc e as bibliotecas que quase todo programa pede. Nada fora da pasta própria.
  elftransFonte = pkgs.applyPatches {
    name = "elftrans";
    src = flake.outPath + "/src/Tools/elftrans";
    patches = [ ./elftrans.patch ];
    patchFlags = [ "-p4" ];
  };
  elftrans = pd.elftrans.overrideAttrs (o: {
    buildPhase = troca [ (t "${/. + builtins.unsafeDiscardStringContext flake.outPath + "/src/Tools/elftrans"}" "${elftransFonte}") ] o.buildPhase;
  });
  ubuntu = f: sha256: pkgs.fetchurl { url = "http://ports.ubuntu.com/ubuntu-ports/pool/main/${f}"; inherit sha256; };
  debs = [
    (ubuntu "g/glibc/libc6_2.39-0ubuntu8_arm64.deb" "04d7cb73e608b41713b63ef915577f7f5d75e95b1b33174e82e05687fdb6cfaf")
    (ubuntu "g/gcc-14/libgcc-s1_14-20240412-0ubuntu1_arm64.deb" "bb1c262f2ac9aeb357d3344a06f22f1057306694f6200896775a03ecced08b13")
    (ubuntu "g/gcc-14/libstdc++6_14-20240412-0ubuntu1_arm64.deb" "cd9ad360c8eee25e1fd9869303f4782eeaa47723594e85631c3def7ec42c3b08")
    (ubuntu "g/gcc-14/gcc-14-base_14-20240412-0ubuntu1_arm64.deb" "a473987e9704cbfa2c795b7c94b57f38ed2b27f7068c8338e1deed9bbf279877")
    (ubuntu "z/zlib/zlib1g_1.3.dfsg-3.1ubuntu2_arm64.deb" "66aaebb68401a88b4f70a5f48e1a516b611fdcaae15208d8aee677c556d2cf01")
    (ubuntu "n/ncurses/libtinfo6_6.4+20240113-1ubuntu2_arm64.deb" "e8d06277be81d0f6e7d49ce796a477a9fc88e755bf3048e0afe44fc14a310b72")
    (ubuntu "n/ncurses/libncursesw6_6.4+20240113-1ubuntu2_arm64.deb" "b301f776112fadae74852adb953e9b3f8ce5f896a4b927a916b402e51d8b08a9")
  ];
  linux = pkgs.runCommand "pacote-linux-2.39" { version = "2.39"; nativeBuildInputs = [ pkgs.dpkg ]; } ''
    for d in ${lib.escapeShellArgs debs}; do dpkg-deb -x $d x; done
    r=$out${P}/linux
    mkdir -p $r/lib $r/libexec $out${P}/bin $out${P}/share/licenses/linux
    find x/usr/lib/aarch64-linux-gnu x/lib/aarch64-linux-gnu -maxdepth 1 \( -name '*.so*' \) -exec cp -P {} $r/lib/ \; 2>/dev/null || true
    test -x $r/lib/ld-linux-aarch64.so.1 -a -e $r/lib/libc.so.6 -a -e $r/lib/libstdc++.so.6
    install -m755 ${elftrans}/usr/bin/elftrans ${elftrans}/usr/bin/elfaot $r/libexec/
    install -m755 ${./linux.sh} $out${P}/bin/linux
    for p in x/usr/share/doc/*/copyright; do cp $p $out${P}/share/licenses/linux/$(basename $(dirname $p)).txt; done
    cp ${flake.outPath}/LICENSE* $out${P}/share/licenses/linux/ 2>/dev/null || cp -r ${flake.outPath}/LICENSES $out${P}/share/licenses/linux/elftrans
  '';

  principais = { inherit nano less htop vim git curl openssh python linux; };

  # as licenças do programa e das bibliotecas que foram ligadas dentro dele
  dentro = with pkgs; {
    nano = [ ncurses ]; less = [ ncurses ]; htop = [ ncurses ]; vim = [ ncurses ];
    git = [ pkgs.curl openssl zlib ]; curl = [ openssl zlib ]; openssh = [ openssl zlib ];
    python = [ openssl libffi bzip2 xz zlib libedit ncurses ];
  };
  licencas = nome: drv: pkgs.runCommand "licencas-${nome}" { } ''
    um() { # um NOME FONTE
      mkdir -p x; if [ -d "$2" ]; then cp -r "$2" x/f; chmod -R u+w x; else tar -xf "$2" -C x; fi
      find x -maxdepth 2 -type f \( -iname 'COPYING*' -o -iname 'LICEN[SC]E*' -o -iname 'NOTICE*' \) | sort | while read -r f; do
        echo "==== $1: $(basename "$f")"; cat "$f"; echo
      done >> $out
      rm -rf x
    }
    ${lib.optionalString (nome != "linux") "um ${nome} ${drv.src}"}
    ${lib.concatMapStrings (d: "um ${d.pname} ${d.src}\n") (dentro.${nome} or [ ])}
    touch $out
  '';
  # uma que continuasse igual à do PureDarwin não teria passado pelo compilador daqui
  iguais = lib.filter (n: pdRapido.${n}.drvPath == pd.${n}.drvPath) rapidos;
  fontes = lib.filterAttrs (n: _: n != "linux") (lib.mapAttrs (_: d: d.src) principais);
in
principais // {
  # tudo o que empacotar.py lê: raizes/NOME, versoes.json e as fontes que as licenças mandam oferecer
  tudo = if iguais != [ ] then throw "sem otimização: ${toString iguais}" else pkgs.runCommand "pacote-tudo" { } ''
    mkdir -p $out/raizes $out/fontes
    ${lib.concatStrings (lib.mapAttrsToList (n: d: ''
      cp -r ${d} $out/raizes/${n}; chmod -R u+w $out/raizes/${n}
      mkdir -p $out/raizes/${n}${P}/share/licenses/${n}
      [ ! -s ${licencas n d} ] || cp ${licencas n d} $out/raizes/${n}${P}/share/licenses/${n}/LICENCAS.txt
      [ -n "$(ls $out/raizes/${n}${P}/share/licenses/${n})" ] || { echo "sem licença: ${n}"; exit 1; }
    '') principais)}
    ${lib.concatStrings (lib.mapAttrsToList (n: s: "ln -s ${s} $out/fontes/${n}\n") fontes)}
    echo ${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: d: d.version) principais))} > $out/versoes.json
  '';
}
