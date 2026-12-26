#!/usr/bin/env bash
# Контейнеры Docker: таблица и управление. Удаления здесь нет.
main() {
export LC_ALL=C.UTF-8 PATH="$PATH:/usr/sbin:/sbin"
set -u
[ "$(id -u)" -eq 0 ] || { echo "Запустите под root (sudo -i)."; exit 1; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' D=$'\e[90m' C=$'\e[36m' N=$'\e[0m'
else G='' Y='' R='' D='' C='' N=''; fi
SEP=$'\x1f'; ROWS=()
title() { printf '\n%s=== %s ===%s\n' "$C" "$1" "$N"; }
warn()  { printf '%s%s%s\n' "$Y" "$1" "$N"; }
err()   { printf '%s%s%s\n' "$R" "$1" "$N"; }
ask()     { read -r -p "$1" REPLY || { echo; exit 0; }; }
confirm() { ask "$1 [y/N]: "; [[ $REPLY == [yYдД] ]]; }
row()   { local IFS=$SEP; ROWS+=("$*"); }
table() { # первая строка ROWS — заголовок
  local -a w=() c; local r i v col n=0
  for r in "${ROWS[@]}"; do
    IFS=$SEP read -ra c <<<"$r"
    for i in "${!c[@]}"; do (( ${#c[i]} > ${w[i]:-0} )) && w[i]=${#c[i]}; done
  done
  for r in "${ROWS[@]}"; do
    IFS=$SEP read -ra c <<<"$r"
    for i in "${!c[@]}"; do
      v=${c[i]}; col=$(color "$v"); (( n == 0 )) && col=$C
      printf '%s%s%s%*s  ' "$col" "$v" "${col:+$N}" $(( w[i] - ${#v} )) ''
    done
    echo; ((n++))
  done
  ROWS=()
}
# настройка из вывода sshd -T
get() { awk -v k="$1" '$1==k{$1="";sub(/^ /,"");print}' <<<"$2" | paste -sd' ' -; }
ssh_ports() { local p; p=$(get port "$(sshd -T 2>/dev/null)"); echo "${p:-22}"; }
color() { case $1 in РАБОТАЕТ) echo "$G";; ПРОБЛЕМА) echo "$Y";; ОШИБКА) echo "$R";; ОСТАНОВЛЕН) echo "$D";; esac; }
command -v docker >/dev/null || { echo "Docker не установлен."; exit 0; }
docker info >/dev/null 2>&1 || { echo "Docker не запущен."; exit 0; }

ago() { local t s; t=$(date -d "$1" +%s 2>/dev/null) || { echo -; return; }
  s=$(( $(date +%s) - t ))
  if (( s >= 86400 )); then echo "$((s/86400)) д"; elif (( s >= 3600 )); then echo "$((s/3600)) ч"; else echo "$((s/60)) мин"; fi; }

NAMES=(); STATES=()
show() {
  local id name st code oom rc start fin health label what when ports rank up=0 total=0
  local -a items=()
  while read -r id; do
    IFS='|' read -r name st code oom rc start fin health < <(docker inspect -f \
      '{{.Name}}|{{.State.Status}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{.RestartCount}}|{{.State.StartedAt}}|{{.State.FinishedAt}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$id" 2>/dev/null) || continue
    name=${name#/}; ((total++))
    ports=$(docker port "$id" 2>/dev/null | sed 's/.*://' | sort -un | paste -sd, -)
    case $st in
      running)
        ((up++)); when=$(ago "$start"); label=РАБОТАЕТ; what="Всё в порядке"; rank=2
        if [[ $health == unhealthy ]]; then label=ПРОБЛЕМА; what="Не проходит healthcheck"; rank=1
        elif (( rc >= 5 && $(date +%s) - $(date -d "$start" +%s) < 600 )); then label=ПРОБЛЕМА; what="Часто перезапускается"; rank=1; fi ;;
      restarting) label=ПРОБЛЕМА; what="Перезапускается, код $code"; when=$(ago "$fin"); rank=1 ;;
      paused) label=ОСТАНОВЛЕН; what="Приостановлен (docker unpause)"; when=-; rank=3 ;;
      created) label=ОСТАНОВЛЕН; what="Создан, не запускался"; when=-; rank=3 ;;
      *)
        when="$(ago "$fin") назад"
        if [[ $oom == true ]]; then label=ОШИБКА; what="Не хватило памяти"; rank=0
        elif [[ $code == 0 || $code == 143 || $code == 137 ]]; then label=ОСТАНОВЛЕН; what="Остановлен, код $code"; rank=3
        else label=ОШИБКА; what="Остановился с ошибкой, код $code"; rank=0; fi ;;
    esac
    items+=("$rank$SEP$name$SEP$label$SEP$when$SEP$rc$SEP${ports:-нет}$SEP$what$SEP$st")
  done < <(docker ps -aq)
  title "Docker"
  echo "Всего $total: работают $up, не работают $((total-up))"
  NAMES=(); STATES=()
  (( total )) || return
  local i=0 line
  row "№" Контейнер Состояние "Сколько времени" Перезапуски Порты "Что это значит"
  while IFS=$SEP read -r rank name label when rc ports what st; do
    ((i++)); NAMES[i]=$name; STATES[i]=$st
    row "$i" "$name" "$label" "$when" "$rc" "$ports" "$what"
  done < <(printf '%s\n' "${items[@]}" | sort -t"$SEP" -k1,1n -k2,2)
  table
}

act() { # действие, нужно ли подтверждение
  local cmd=$1 i out found=0
  for i in "${!NAMES[@]}"; do
    case $cmd:${STATES[i]} in
      start:exited|start:created|start:dead|stop:running|stop:restarting|restart:running|restart:restarting|restart:exited)
        echo "  $i) ${NAMES[i]}"; found=1 ;;
    esac
  done
  (( found )) || { echo "Подходящих контейнеров нет."; return; }
  ask "Номер (0 — отмена): "; i=$REPLY
  [[ $i =~ ^[1-9][0-9]*$ && -n ${NAMES[i]:-} ]] || return
  case $cmd:${STATES[i]} in
    start:exited|start:created|start:dead|stop:running|stop:restarting|restart:running|restart:restarting|restart:exited) ;;
    *) err "Это действие к контейнеру не подходит."; return ;;
  esac
  [[ $cmd == start ]] || confirm "Выполнить $cmd для ${NAMES[i]}?" || return
  out=$(docker "$cmd" "${NAMES[i]}" 2>&1) || err "$out"
}

show
while true; do
  printf '\n1) Запустить контейнер\n2) Остановить контейнер\n3) Перезапустить контейнер\n4) Посмотреть журнал (50 строк)\n5) Обновить таблицу\n0) Назад в главное меню\n'
  ask "Выбор: "
  case $REPLY in
    1) act start; show;; 2) act stop; show;; 3) act restart; show;;
    4) ask "Номер контейнера: "; [[ $REPLY =~ ^[1-9][0-9]*$ && -n ${NAMES[REPLY]:-} ]] && docker logs --tail 50 "${NAMES[REPLY]}" 2>&1 ;;
    5) show;; 0) break;;
  esac
done
}
main "$@"
