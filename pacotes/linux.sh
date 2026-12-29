#!/bin/sh
# linux - roda um programa de Linux (arm64) sem mudar nada nele
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
r=/opt/puredarwin/linux
if [ $# -eq 0 ]; then
  echo "uso: linux PROGRAMA [opções]"
  echo "Roda um programa de Linux para arm64 (64 bits). As bibliotecas dele podem ficar em $r/lib"
  exit 2
fi
if [ ! -f "$1" ]; then
  echo "linux: não achei $1" >&2
  exit 127
fi
export ELFTRANS_SYSROOT=$r ELFTRANS_ELFAOT=$r/libexec/elfaot
export LD_LIBRARY_PATH="$r/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec $r/libexec/elftrans "$@"
