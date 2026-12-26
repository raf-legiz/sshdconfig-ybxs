#!/usr/bin/env bash
# Fail2ban: баны, белый список, настройка защиты. Изменения только после подтверждения.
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
color() { case $1 in ПОВТОРНЫЙ) echo "$Y";; ЗАБАНЕН) echo "$R";; esac; }
command -v fail2ban-client >/dev/null || { echo "Fail2ban не установлен (apt install fail2ban)."; exit 0; }
command -v python3 >/dev/null || { err "Нужен python3."; exit 1; }
DB=/var/lib/fail2ban/fail2ban.sqlite3
WL=/etc/fail2ban/jail.d/zz-whitelist.local
PROT=/etc/fail2ban/jail.d/zz-protect.local
PURGE=/etc/fail2ban/fail2ban.d/zz-dbpurge.local

running() { fail2ban-client ping >/dev/null 2>&1; }
jails() { fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' ' '; }
valid_ip() { python3 -c 'import ipaddress,sys; ipaddress.ip_address(sys.argv[1])' "$1" 2>/dev/null; }
in_nets() { # IP, список адресов и сетей
  python3 - "$@" <<'PY'
import ipaddress,sys
ip=ipaddress.ip_address(sys.argv[1])
for n in sys.argv[2:]:
    try:
        if ip in ipaddress.ip_network(n,strict=False): sys.exit(0)
    except ValueError: pass
sys.exit(1)
PY
}
my_ip() {
  local ip=${SSH_CONNECTION:-}; ip=${ip%% *}
  if [[ -z $ip ]]; then ip=$(who -m 2>/dev/null | sed -n 's/.*(\(.*\)).*/\1/p'); ip=${ip%%:S.*}
    [[ -z $ip ]] || valid_ip "$ip" || ip=$(getent ahosts "$ip" | awk '{print $1; exit}'); fi
  valid_ip "$ip" && echo "$ip"
}
ignored() { local j; for j in $(jails); do fail2ban-client get "$j" ignoreip 2>/dev/null; done | sed -n 's/^[|`]- *//p' | sort -u; }
banned() { local j; for j in $(jails); do fail2ban-client get "$j" banip --with-time 2>/dev/null | sed "/^$/d; s/^/$j /"; done; }
total_bans() { python3 - "$DB" "$1" <<'PY' 2>/dev/null || echo '?'
import sqlite3,sys
c=sqlite3.connect('file:%s?mode=ro'%sys.argv[1],uri=True)
print(c.execute('select count(*) from bans where ip=?',(sys.argv[2],)).fetchone()[0])
PY
}
history() { python3 - "$DB" "${1:-}" <<'PY' || warn "База Fail2ban недоступна."
import sqlite3,sys,time
c=sqlite3.connect('file:%s?mode=ro'%sys.argv[1],uri=True)
q='select timeofban,ip,jail,bantime from bans'
a=()
if sys.argv[2]: q+=' where ip=?'; a=(sys.argv[2],)
rows=c.execute(q+' order by timeofban desc limit 30',a).fetchall()
for t,ip,j,b in rows:
    state='навсегда' if b<0 else ('действует' if t+b>time.time() else 'истёк')
    print(time.strftime('%d.%m %H:%M',time.localtime(t)),ip,j,state,sep='  ')
if not rows: print('Записей нет.')
PY
}
ssh_log() {
  if command -v journalctl >/dev/null; then journalctl -q -o short-iso --since -7days -t sshd -t sshd-session 2>/dev/null
  else cat /var/log/auth.log 2>/dev/null; fi
}
dur() { local t=$1; if (( t < 0 )); then echo навсегда; elif (( t >= 86400 )); then echo "$((t/86400)) д"
  elif (( t >= 3600 )); then echo "$((t/3600)) ч $((t%3600/60)) мин"; else echo "$((t/60)) мин"; fi; }

show() {
  running || { title "Fail2ban"; warn "Служба остановлена."; return; }
  title "Fail2ban: служба работает"
  local me; me=$(my_ip)
  local j ip d1 t1 sec d2 t2 i=0 n st left end log dns cc lines
  local -a list=() ips=()
  while read -r j ip d1 t1 _ sec _ d2 t2; do
    [[ -n $ip ]] || continue
    if [[ $ip == "$me" ]]; then list=("$j $ip $d1 $t1 $sec $d2 $t2" "${list[@]}"); err "ВНИМАНИЕ: ваш IP $me забанен ($j)."
    else list+=("$j $ip $d1 $t1 $sec $d2 $t2"); fi
  done < <(banned)
  if (( ! ${#list[@]} )); then echo "Сейчас никто не забанен."; else
    row "№" IP Jail Забанен Срок Разбан Осталось "Банов всего" Статус
    for lines in "${list[@]}"; do
      read -r j ip d1 t1 sec d2 t2 <<<"$lines"
      n=$(total_bans "$ip"); st=ЗАБАНЕН; [[ $n =~ ^[0-9]+$ ]] && (( n > 1 )) && st=ПОВТОРНЫЙ
      if (( sec < 0 )); then end=никогда; left=-
      else end=$(date -d "$d2 $t2" '+%d.%m %H:%M'); left=$(dur $(( $(date -d "$d2 $t2" +%s) - $(date +%s) ))); fi
      ips[++i]=$ip
      row "$i" "$ip" "$j" "$(date -d "$d1 $t1" '+%d.%m %H:%M')" "$(dur "$sec")" "$end" "$left" "$n" "$st"
    done
    table
    echo; log=$(ssh_log)
    row "№" DNS-имя Страна Попыток Логины "Первая попытка" "Последняя попытка"
    for i in "${!ips[@]}"; do
      ip=${ips[i]}
      lines=$(grep -wF -- "$ip" <<<"$log" | grep -E 'Failed |Invalid user')
      dns=$(timeout 2 getent hosts "$ip" | awk '{print $2}')
      cc=неизвестно; command -v geoiplookup >/dev/null && cc=$(geoiplookup "$ip" | head -n1 | sed 's/.*: //')
      n=$(grep -c . <<<"$lines")
      row "$i" "${dns:-нет}" "$cc" "$n" \
        "$(sed -nE 's/.*(Invalid user|Failed [a-z-]+ for( invalid user)?) ([^ ]+) from.*/\3/p' <<<"$lines" | sort -u | head -n5 | paste -sd, - | grep . || echo -)" \
        "$( (( n )) && head -n1 <<<"$lines" | cut -c1-16 || echo -)" "$( (( n )) && tail -n1 <<<"$lines" | cut -c1-16 || echo -)"
    done
    table
    echo "${D}Попытки — по журналу SSH за 7 дней.${N}"
  fi
  title "История банов (последние 30)"; history
}

ban() {
  local ip j me own
  ask "IP для бана: "; ip=$REPLY
  valid_ip "$ip" || { err "Неверный IP."; return; }
  me=$(my_ip)
  if [[ -z $me ]]; then ask "Не удалось определить ваш IP. Введите его: "; me=$REPLY
    valid_ip "$me" || { err "Без вашего IP бан не выполняю."; return; }; fi
  own="$me 127.0.0.0/8 ::1 $(hostname -I 2>/dev/null)"
  in_nets "$ip" $own $(ignored) && { err "Это ваш адрес, адрес сервера или адрес из белого списка."; return; }
  ask "Jail [sshd]: "; j=${REPLY:-sshd}
  [[ " $(jails) " == *" $j "* ]] || { err "Нет такого jail."; return; }
  confirm "Забанить $ip в $j?" && fail2ban-client set "$j" banip "$ip" >/dev/null
}
unban() {
  ask "IP для разбана: "
  valid_ip "$REPLY" || { err "Неверный IP."; return; }
  confirm "Разбанить $REPLY во всех jail?" && fail2ban-client unban "$REPLY"
}

# записать файл, проверить конфигурацию; при ошибке вернуть как было
BK=()
put() { local f=$1 b=''; mkdir -p "$(dirname "$f")"; [[ -f $f ]] && { b=$(mktemp); cp -p "$f" "$b"; }; cat >"$f"; chmod 644 "$f"; BK+=("$f|$b"); }
restore() { local e f b; for e in "${BK[@]}"; do f=${e%|*}; b=${e#*|}; if [[ -n $b ]]; then cp -p "$b" "$f"; else rm -f "$f"; fi; done; }
cleanup() { local e; for e in "${BK[@]}"; do [[ -z ${e#*|} ]] || rm -f "${e#*|}"; done; BK=(); }
apply() {
  if ! fail2ban-client -t >/dev/null; then restore; cleanup; err "Проверка не пройдена, вернул прежние файлы."; return 1; fi
  if ! systemctl restart fail2ban || ! { sleep 3; running; }; then
    restore; systemctl restart fail2ban; cleanup; err "Служба не запустилась, вернул прежние файлы."; return 1
  fi
  cleanup; echo "Применено."
}
write_wl() { printf '# Управляется fail2ban.sh\n[DEFAULT]\nignoreip = %s\n' "$*" | put "$WL"; }

whitelist() {
  running || { err "Служба остановлена."; return; }
  local -a cur new=(); local x
  mapfile -t cur < <( { ignored; printf '127.0.0.0/8\n::1\n'; } | sort -u )
  echo "Белый список:"; printf '  %s\n' "${cur[@]}"
  printf '1) Добавить\n2) Удалить\n0) Назад\n'; ask "Выбор: "
  case $REPLY in
    1) ask "IP или сеть: "
       python3 -c 'import ipaddress,sys; ipaddress.ip_network(sys.argv[1],strict=False)' "$REPLY" 2>/dev/null || { err "Неверный адрес."; return; }
       x=$REPLY; confirm "Добавить $x?" || return; write_wl "${cur[@]}" "$x"; apply ;;
    2) ask "Что удалить: "
       [[ $REPLY != 127.0.0.0/8 && $REPLY != ::1 ]] || { err "Локальные адреса не удаляются."; return; }
       for x in "${cur[@]}"; do [[ $x == "$REPLY" ]] || new+=("$x"); done
       (( ${#new[@]} < ${#cur[@]} )) || { err "Нет в списке."; return; }
       confirm "Удалить $REPLY?" && { write_wl "${new[@]}"; apply; } ;;
  esac
}

protect() {
  local ports me back='' rback='auto'
  ports=$(ssh_ports | tr ' ' ,)
  if [[ ! -f /var/log/auth.log ]]; then
    python3 -c 'import systemd.journal' 2>/dev/null || { err "Нет /var/log/auth.log и python3-systemd: установите пакет python3-systemd."; return; }
    back='backend = systemd'
  fi
  echo "Будет применено: 4 попытки за 10 минут, бан 1 ч с удвоением до 24 ч, режим sshd aggressive,"
  echo "recidive (3 бана за сутки — все порты на 24 ч), история 90 дней. Порты SSH: $ports"
  me=$(my_ip)
  if [[ -z $me ]]; then ask "Ваш IP для белого списка (пусто — пропустить): "; me=$REPLY; valid_ip "$me" || me=''; fi
  local -a cur; mapfile -t cur < <( { ignored; printf '127.0.0.0/8\n::1\n'; } | sort -u )
  local add=0
  if [[ -n $me ]]; then confirm "Добавить ваш IP $me в белый список?" && add=1; fi
  (( add )) || warn "Без белого списка можно заблокировать себя. Убедитесь, что есть консоль хостера."
  confirm "Применить настройки?" || return
  (( add )) && write_wl "${cur[@]}" "$me"
  printf '[Definition]\ndbpurgeage = 90d\n' | put "$PURGE"
  put "$PROT" <<CONF
# Управляется fail2ban.sh
[DEFAULT]
bantime.increment = true
bantime.factor = 1
bantime.maxtime = 24h
bantime.overalljails = true

[sshd]
enabled = true
$back
port = $ports
mode = aggressive
maxretry = 4
findtime = 10m
bantime = 1h

[recidive]
enabled = true
backend = $rback
logpath = /var/log/fail2ban.log
banaction = %(banaction_allports)s
maxretry = 3
findtime = 1d
bantime = 24h
CONF
  [[ -f /var/log/fail2ban.log ]] || touch /var/log/fail2ban.log
  apply
}

show
while true; do
  printf '\n1) Забанить IP\n2) Разбанить IP\n3) Белый список: показать, добавить, удалить\n4) История по одному IP\n5) Настроить максимальную защиту\n6) Обновить таблицу\n0) Назад в главное меню\n'
  ask "Выбор: "
  case $REPLY in
    1) ban; show;; 2) unban; show;; 3) whitelist;;
    4) ask "IP: "; valid_ip "$REPLY" && history "$REPLY";;
    5) protect;; 6) show;; 0) break;;
  esac
done
}
main "$@"
