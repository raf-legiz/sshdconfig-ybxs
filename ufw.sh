#!/usr/bin/env bash
# Порты и правила UFW. Каждое изменение — после показа команды и подтверждения.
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
color() { case $1 in "Порт SSH"*) echo "$G";; "Лишнее"*|*"в обход UFW") echo "$Y";; esac; }
command -v ufw >/dev/null || { echo "UFW не установлен."; exit 0; }

# все порты SSH: из конфигурации, из фактически слушающих и из текущей сессии
SSHP=" $( { ssh_ports | tr ' ' '\n'
  ss -H -tlnp 2>/dev/null | awk '/"sshd"/{n=split($4,a,":"); if(a[n]<6000||a[n]>6099) print a[n]}'
  [[ -n ${SSH_CONNECTION:-} ]] && awk '{print $4}' <<<"$SSH_CONNECTION"; } | sort -un | paste -sd' ' -) "
is_ssh() { [[ $SSHP == *" $1 "* ]]; }

covers() { # «80,443» или «6000:6010», порт
  local q
  for q in ${1//,/ }; do
    if [[ $q == *:* ]]; then (( $2 >= ${q%:*} && $2 <= ${q#*:} )) && return 0
    elif [[ $q == "$2" ]]; then return 0; fi
  done
  return 1
}

show() {
  local S RULES key proto port a ext to action src t tp st svc use note i=0 def
  S=$(ufw status verbose 2>/dev/null)
  declare -A ADDR=() SVC=() DOCK=()
  local proc addr name
  while read -r proto _ _ _ addr _ proc; do
    key=${addr##*:}/$proto; a=${addr%:*}
    name=$(grep -o '"[^"]*"' <<<"$proc" | tr -d '"' | sort -u | paste -sd, -)
    ADDR[$key]+=" $a"
    [[ ,${SVC[$key]:-}, == *",${name:-?},"* ]] || SVC[$key]+="${SVC[$key]:+,}${name:-?}"
  done < <(ss -H -tulnp 2>/dev/null)
  if command -v docker >/dev/null; then
    local cn line
    while read -r cn; do
      while read -r cp _ addr; do
        [[ -n $addr ]] || continue
        a=${addr%:*}; [[ $a == 127.* || $a == '[::1]' || $a == ::1 ]] && continue
        DOCK[${addr##*:}/${cp#*/}]=$cn
      done < <(docker port "$cn" 2>/dev/null)
    done < <(docker ps --format '{{.Names}}' 2>/dev/null)
  fi
  for key in "${!DOCK[@]}"; do [[ -n ${ADDR[$key]+x} ]] || { ADDR[$key]=0.0.0.0; SVC[$key]=docker-proxy; }; done
  RULES=$(grep -E ' (ALLOW|LIMIT|DENY|REJECT)' <<<"$S" | grep -vE ' (ALLOW|LIMIT|DENY|REJECT) (OUT|FWD)' \
    | sed -E 's/ \([^)]*\)//g; s/ {2,}/\t/g')
  # порты из правил, которые никто не слушает
  while IFS=$'\t' read -r to action src; do
    [[ $to =~ ^([0-9][0-9:,]*)(/(tcp|udp))?$ ]] || continue
    t=${BASH_REMATCH[1]}; tp=${BASH_REMATCH[3]:-tcp}
    for key in "${!ADDR[@]}"; do [[ ${key#*/} == "$tp" ]] && covers "$t" "${key%/*}" && continue 2; done
    ADDR[$t/$tp]=''
  done <<<"$RULES"

  title "UFW и порты"
  def=$(grep '^Default:' <<<"$S")
  if grep -q '^Status: active' <<<"$S"; then echo "UFW включён. $def"
  else warn "UFW выключен: правила не действуют."; fi
  row "№" Порт UFW Служба Используется "Что это значит"
  while read -r key; do
    [[ -n $key ]] || continue
    port=${key%/*}; proto=${key#*/}; ext=0
    for a in ${ADDR[$key]:-}; do [[ $a == 127.* || $a == '[::1]' || $a == *%lo ]] || ext=1; done
    st=ЗАКРЫТ; [[ $def == *"allow (incoming)"* ]] && st=ОТКРЫТ
    local hasrule=0
    while IFS=$'\t' read -r to action src; do
      [[ -n $to ]] || continue
      t=${to%/*}; tp=''; [[ $to == */* ]] && tp=${to#*/}
      [[ -z $tp || $tp == "$proto" ]] || continue
      [[ $t == "$port" ]] || { [[ $port =~ ^[0-9]+$ ]] && covers "$t" "$port"; } || continue
      hasrule=1
      if [[ $action == ALLOW* || $action == LIMIT* ]]; then st=ОТКРЫТ; [[ $src == Anywhere* ]] || st="ОТКРЫТ по IP"
      else st=ЗАКРЫТ; fi
      break
    done <<<"$RULES"
    grep -q '^Status: active' <<<"$S" || st=выключен
    svc=${SVC[$key]:-нет}; use=да; [[ $svc == нет ]] && use=нет
    [[ -n ${DOCK[$key]:-} ]] && svc="$svc (${DOCK[$key]})"
    if is_ssh "$port" && [[ $proto == tcp ]]; then note="Порт SSH, закрывать нельзя"
    elif [[ -n ${DOCK[$key]:-} ]]; then note="Доступен через Docker в обход UFW"
    elif [[ $use == нет ]]; then note="Лишнее правило, можно удалить"; [[ $st == ЗАКРЫТ ]] && note="Закрыт, службы нет"
    elif (( ! ext )); then note="Доступен только с самого сервера"
    elif [[ $st == ОТКРЫТ* ]]; then note="Доступен по сети"
    elif [[ $st == выключен ]]; then note="Не защищён файрволом"
    else note="Закрыт файрволом"; fi
    row "$((++i))" "$key" "$st" "$svc" "$use" "$note"
  done < <(printf '%s\n' "${!ADDR[@]}" | sort -t/ -k1n -k2)
  table
}

run() { echo "Команда: $*"; confirm "Выполнить?" && "$@"; }
ask_port() {
  ask "Порт: "; P=$REPLY
  [[ $P =~ ^[1-9][0-9]{0,4}$ ]] && (( P <= 65535 )) || { err "Неверный порт."; return 1; }
  ask "Протокол tcp/udp [tcp]: "; PR=${REPLY:-tcp}
  [[ $PR == tcp || $PR == udp ]] || { err "Неверный протокол."; return 1; }
}
open_port() {
  ask_port || return
  ask "Только с IP (пусто — отовсюду): "
  if [[ -z $REPLY ]]; then run ufw allow "$P/$PR"
  elif [[ $REPLY =~ ^[0-9a-fA-F:.]+(/[0-9]{1,3})?$ ]]; then run ufw allow proto "$PR" from "$REPLY" to any port "$P"
  else err "Неверный адрес."; fi
}
close_port() {
  ask_port || return
  is_ssh "$P" && [[ $PR == tcp ]] && { err "Порт SSH закрывать нельзя."; return; }
  warn "Правила «разрешить с IP» и опубликованные порты Docker могут остаться доступными."
  run ufw deny "$P/$PR"
}
delete_rule() {
  local -a R W; local i n r act p q
  mapfile -t R < <(ufw show added 2>/dev/null | sed -n "s/^ufw //p" | sed -E "s/ comment '.*'$//")
  (( ${#R[@]} )) || { echo "Правил нет."; return; }
  for i in "${!R[@]}"; do echo "$((i+1))) ${R[i]}"; done
  ask "Номер правила (0 — отмена): "; n=$REPLY
  [[ $n =~ ^[1-9][0-9]*$ ]] && (( n <= ${#R[@]} )) || return
  r=${R[n-1]}; read -ra W <<<"$r"
  if [[ " $r " =~ \ (allow|limit)\  ]]; then
    p=''
    if [[ " $r " =~ \ port\ ([^ ]+) ]]; then p=${BASH_REMATCH[1]}
    elif [[ " $r " != *" from "* ]]; then p=${W[-1]%/*}; fi
    # без номера порта (профиль, правило по адресу) безопасность не проверить
    if [[ ! $p =~ ^[0-9:,]+$ ]]; then
      warn "Правило без номера порта: оно может давать вам доступ по SSH."
      [[ ${p,,} != *ssh* ]] || { err "Это правило SSH, удалять нельзя."; return; }
      ask "Введите «удалить», если уверены: "; [[ $REPLY == удалить ]] || return
    else
      for q in $SSHP; do covers "$p" "$q" && { err "Правило разрешает порт SSH, удалять нельзя."; return; }; done
    fi
  fi
  run ufw delete "${W[@]}"
}
enable_ufw() {
  local p
  warn "Будут разрешены порты SSH:$SSHP. Остальные входящие закроются по правилу по умолчанию."
  confirm "Разрешить порты SSH и включить UFW?" || return
  for p in $SSHP; do ufw allow "$p/tcp" || { err "Не удалось разрешить $p, UFW не включаю."; return; }; done
  ufw --force enable
}

show
while true; do
  printf '\n1) Открыть порт\n2) Закрыть порт\n3) Удалить правило\n4) Обновить таблицу\n5) Включить UFW\n0) Назад в главное меню\n'
  ask "Выбор: "
  case $REPLY in
    1) open_port; show;; 2) close_port; show;; 3) delete_rule; show;; 4) show;; 5) enable_ufw; show;; 0) break;;
  esac
done
}
main "$@"
