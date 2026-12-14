#!/usr/bin/env bash
# mem-avail.sh: imprime só a memória disponível em MiB (a unidade do `free -m`), inteiro.
#   Linux:  MemAvailable de /proc/meminfo. Em contêiner costuma ser o valor do host (salvo
#           lxcfs), não o do cgroup: o limiar pode superestimar.
#   Darwin: (free + inactive + speculative) do vm_stat × tamanho da página.
# Sem fonte legível: stdout `indisponível`, exit 2 e a causa no stderr
# (`mem-avail: sem-fonte|sem-awk|sem-MemAvailable|vm_stat-falhou|vm_stat-ilegível`).
# Quem decide fan-out trata `indisponível` como "sem memória medida": revisão sequencial.
# Substitui `free -m`, que não existe no macOS.
# MEM_AVAIL_PROC escolhe o arquivo lido no lugar de /proc/meminfo (testes).
set -u

proc=${MEM_AVAIL_PROC:-/proc/meminfo}

unavailable() { echo "mem-avail: $1" >&2; echo "indisponível"; exit 2; }

command -v awk >/dev/null 2>&1 || unavailable sem-awk

if [ -r "$proc" ]; then
  kb=$(awk '/^MemAvailable:/ { print $2; exit }' "$proc" 2>/dev/null)
  case "$kb" in
    ''|*[!0-9]*) unavailable sem-MemAvailable ;;
  esac
  echo $((kb / 1024))
  exit 0
fi

if command -v vm_stat >/dev/null 2>&1; then
  out=$(vm_stat 2>/dev/null) || unavailable vm_stat-falhou
  mb=$(printf '%s\n' "$out" | awk '
    /page size of/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+$/) size = $i }
    /^Pages free:/ { gsub(/\./, "", $3); pages += $3; seen = 1 }
    /^Pages inactive:/ { gsub(/\./, "", $3); pages += $3 }
    /^Pages speculative:/ { gsub(/\./, "", $3); pages += $3 }
    END { if (seen && size > 0) printf "%d", pages * size / 1048576 }')
  case "$mb" in
    ''|*[!0-9]*) unavailable vm_stat-ilegível ;;
  esac
  echo "$mb"
  exit 0
fi

unavailable sem-fonte
