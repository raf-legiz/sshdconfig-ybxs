#!/usr/bin/env bash
# Аудит SSH-сервера (Debian/Ubuntu). Только чтение: ничего не меняет.
# Всё внутри main: недокачанный файл не выполнится частично.
main() {
export LC_ALL=C.UTF-8 PATH="$PATH:/usr/sbin:/sbin"
set -u
[ "$(id -u)" -eq 0 ] || { echo "Запустите под root (sudo)."; exit 1; }

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  G=$'\e[32m' Y=$'\e[33m' R=$'\e[31m' D=$'\e[90m' C=$'\e[36m' N=$'\e[0m'
else G='' Y='' R='' D='' C='' N=''; fi
SEP=$'\x1f'; ROWS=(); NOK=0; NWARN=0; NFAIL=0

title() { printf '\n%s=== %s ===%s\n' "$C" "$1" "$N"; }
skip()  { printf '%sне проверено: %s%s\n' "$D" "$1" "$N"; }
count() { case $1 in OK) ((NOK++));; WARN) ((NWARN++));; FAIL) ((NFAIL++));; esac; }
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
      v=${c[i]}; col=''
      case $v in OK) col=$G;; WARN) col=$Y;; FAIL) col=$R;; "не проверено"|остановлен) col=$D;; esac
      (( n == 0 )) && col=$C
      printf '%s%s%s%*s  ' "$col" "$v" "${col:+$N}" $(( w[i] - ${#v} )) ''
    done
    echo; ((n++))
  done
  ROWS=()
}
get() { awk -v k="$1" '$1==k{$1="";sub(/^ /,"");print}' <<<"$2" | paste -sd' ' -; }
loopback() { [[ $1 == 127.* || $1 == '[::1]' || $1 == *%lo ]]; }

CFG=$(sshd -T 2>/dev/null) || CFG=''
PORTS=$(get port "$CFG"); PORTS=${PORTS:-22}

# ---------- Порт ----------
title "Порт SSH"
v4=() v6=() found=()
while read -r _ _ _ addr _ proc; do
  p=${addr##*:}; a=${addr%:*}
  [[ $proc == *'"sshd"'* || ( $proc == *'"systemd"'* && " $PORTS " == *" $p "* ) ]] || continue
  loopback "$a" && (( p >= 6000 && p < 6100 )) && continue   # X11-пересылка
  found+=("$p")
  case $a in \[*) v6+=("$addr");; \*) v4+=("$addr"); v6+=("$addr");; *) v4+=("$addr");; esac
done < <(ss -H -tlnp 2>/dev/null)
if command -v ss >/dev/null; then
  echo "SSH порт: $(printf '%s\n' "${found[@]:-не найден}" | sort -u | paste -sd' ' -)"
  echo "IPv4: ${v4[*]:-не слушает}"
  echo "IPv6: ${v6[*]:-не слушает}"
else count WARN; skip "нет команды ss"; fi

# ---------- Настройки ----------
title "Настройки SSH"
chk() { count "$3"; row "$1" "${2:--}" "$3" "$4"; }
if [ -n "$CFG" ]; then
  row Параметр Значение Статус Рекомендация
  pw=$(get passwordauthentication "$CFG"); kb=$(get kbdinteractiveauthentication "$CFG")
  v=$(get permitrootlogin "$CFG"); s=OK
  [ "$v" != no ] && s=WARN
  [[ $v == yes && ( $pw == yes || $kb == yes ) ]] && s=FAIL
  chk PermitRootLogin "$v" $s "no"
  for spec in PasswordAuthentication:no:WARN KbdInteractiveAuthentication:no:WARN \
    PubkeyAuthentication:yes:WARN PermitEmptyPasswords:no:FAIL AllowTcpForwarding:no:WARN \
    AllowAgentForwarding:no:WARN X11Forwarding:no:WARN PermitTunnel:no:WARN; do
    IFS=: read -r k good bad <<<"$spec"
    v=$(get "${k,,}" "$CFG"); [ "$v" = "$good" ] && s=OK || s=$bad
    chk "$k" "$v" "$s" "$good"
  done
  v=$(get maxauthtries "$CFG"); (( ${v:-6} <= 4 )) && s=OK || s=WARN; chk MaxAuthTries "$v" $s "3-4"
  v=$(get clientaliveinterval "$CFG"); [ "${v:-0}" != 0 ] && s=OK || s=WARN; chk ClientAliveInterval "$v" $s "300"
  v=$(get allowusers "$CFG"); [ -n "$v" ] && s=OK || s=WARN; chk AllowUsers "$v" $s "список администраторов"
  [[ " $PORTS " == *" 22 "* ]] && s=WARN || s=OK; chk Port "$PORTS" $s "нестандартный (по желанию)"
  table
else skip "sshd -T не выполнился (ошибка в конфиге или sshd не установлен)"; fi

# ---------- Конфигурация и права ----------
title "Конфигурация и права"
row Проверка Результат Статус
M=/etc/ssh/sshd_config
if command -v sshd >/dev/null; then
  if err=$(sshd -t 2>&1); then chk "Синтаксис (sshd -t)" "без ошибок" OK ''
  else chk "Синтаксис (sshd -t)" "$(head -n1 <<<"$err")" FAIL ''; fi
else row "Синтаксис (sshd -t)" "sshd не найден" "не проверено"; fi
# параметры до первого Match
params() { awk 'tolower($1)=="match"{nextfile} NF && $1!~/^#/{print tolower($1)}' "$@" 2>/dev/null |
  grep -vxE 'port|listenaddress|hostkey|acceptenv|subsystem|include|allowusers|denyusers|allowgroups|denygroups' | sort; }
if [ -r $M ]; then
  d=$(params $M | uniq -d | paste -sd, -)
  [ -z "$d" ] && chk "Дубли параметров" нет OK '' || chk "Дубли параметров" "$d" WARN ''
  shopt -s nullglob; drop=(/etc/ssh/sshd_config.d/*.conf); shopt -u nullglob
  o=''; (( ${#drop[@]} )) && o=$(comm -12 <(params $M | uniq) <(params "${drop[@]}" | uniq) | paste -sd, -)
  [ -z "$o" ] && chk "Перекрытие из sshd_config.d" нет OK '' || chk "Перекрытие из sshd_config.d" "$o" WARN ''
  grep -qiE '^\s*Match\s' $M "${drop[@]}" && chk "Блоки Match" есть WARN '' || chk "Блоки Match" нет OK ''
else row "$M" "не читается" "не проверено"; fi
perm() { # файл, запрещённые биты
  [ -e "$1" ] || return 0
  local m; m=$(stat -Lc %a "$1")
  (( 8#$m & 8#$2 )) && chk "Права $1" "$m" WARN '' || chk "Права $1" "$m" OK ''
}
perm $M 022
for f in /etc/ssh/ssh_host_*_key; do perm "$f" 077; done

# ---------- Пользователи ----------
accounts=("Пользователь${SEP}UID${SEP}Группы${SEP}Каталог${SEP}Оболочка${SEP}Пароль${SEP}sudo")
access=("Пользователь${SEP}Вход по SSH${SEP}По паролю${SEP}По ключу${SEP}Туннели")
keys=("Пользователь${SEP}Тип${SEP}Бит${SEP}Отпечаток${SEP}Комментарий${SEP}Статус")
hidden=0
match() { # имя, список шаблонов по одному в строке
  local pat
  while read -r pat; do pat=${pat%@*}; [ -n "$pat" ] && [[ $1 == $pat ]] && return 0; done <<<"$2"
  return 1
}
lines() { awk -v k="$1" '$1==k{print $2}' <<<"$2"; }
while IFS=: read -r u _ uid _ _ home shell; do
  nologin=0; [[ $shell =~ (nologin|false|sync|halt|shutdown)$ ]] && nologin=1
  if (( uid != 0 && nologin && (uid < 1000 || uid == 65534) )); then ((hidden++)); continue; fi
  groups=$(id -Gn "$u" 2>/dev/null | tr ' ' ,)
  case $(passwd -S "$u" 2>/dev/null | awk '{print $2}') in
    P) ps=задан;; L) ps=заблокирован;; NP) ps=пустой; count FAIL;; *) ps="?";; esac
  sudo_=нет
  if (( uid == 0 )) || { command -v sudo >/dev/null && sudo -l -U "$u" 2>/dev/null | grep -q 'may run'; }; then sudo_=да; fi
  IFS=$SEP; accounts+=("$u$SEP$uid$SEP${groups:--}$SEP${home:--}$SEP${shell:--}$SEP$ps$SEP$sudo_"); unset IFS
  # настройки с учётом Match для внешнего адреса-примера
  U=$(sshd -T -C "user=$u,host=client,addr=203.0.113.1,laddr=127.0.0.1,lport=${PORTS%% *}" 2>/dev/null) || U=$CFG

  nkeys=0
  akf=$(get authorizedkeysfile "$U"); read -ra files <<<"${akf:-.ssh/authorized_keys}"
  for f in "${files[@]}"; do
    f=${f//%h/$home}; f=${f//%u/$u}; [[ $f == /* ]] || f=$home/$f
    [ -f "$f" ] || continue
    perm "$(dirname "$f")" 022; perm "$f" 022
    while read -r bits fp rest; do
      [[ $fp == *:* ]] || continue
      type=${rest##*\(}; type=${type%\)}; com=${rest% (*}; s=OK
      [[ $type == DSA || ( $type == RSA && $bits -lt 3072 ) ]] && s=WARN
      count $s; ((nkeys++)); keys+=("$u$SEP$type$SEP$bits$SEP$fp$SEP${com:--}$SEP$s")
    done < <(ssh-keygen -lf "$f" 2>/dev/null)
  done

  if [ -z "$U" ]; then access+=("$u${SEP}не проверено${SEP}-${SEP}-${SEP}-"); continue; fi
  ok=1
  match "$u" "$(lines denyusers "$U")" && ok=0
  al=$(lines allowusers "$U"); [ -n "$al" ] && ! match "$u" "$al" && ok=0
  dg=$(lines denygroups "$U"); ag=$(lines allowgroups "$U"); ing=0
  for g in ${groups//,/ }; do
    match "$g" "$dg" && ok=0
    match "$g" "$ag" && ing=1
  done
  [ -n "$ag" ] && (( ! ing )) && ok=0
  (( nologin )) && ok=0
  root=$(get permitrootlogin "$U")
  (( uid == 0 )) && [ "$root" = no ] && ok=0
  p=нет k=нет
  if [[ $(get passwordauthentication "$U") == yes || $(get kbdinteractiveauthentication "$U") == yes ]]; then
    [ $ps = задан ] && p=да
    [ $ps = пустой ] && [ "$(get permitemptypasswords "$U")" = yes ] && p=да
    (( uid == 0 )) && [ "$root" != yes ] && p=нет
  fi
  [ "$(get pubkeyauthentication "$U")" = yes ] && { (( nkeys )) && k=да || k="нет, ключа нет"; }
  (( ok )) || { p=нет; k=нет; }
  in=нет t=нет
  if [[ $p == да || $k == да ]]; then
    in=да; (( uid == 0 )) && [ "$root" = forced-commands-only ] && in="только команды"
    t=$(get allowtcpforwarding "$U"); [ "$t" = yes ] && t=да; [ "$t" = no ] && t=нет
  fi
  access+=("$u$SEP$in$SEP$p$SEP$k$SEP$t")
done < <(getent passwd)
table   # проверки конфигурации и прав

title "Пользователи: учётные записи"; ROWS=("${accounts[@]}"); table
echo "${D}Служебных учётных записей без входа: $hidden${N}"
title "Пользователи: доступ по SSH"; ROWS=("${access[@]}"); table
title "SSH-ключи"
if (( ${#keys[@]} > 1 )); then ROWS=("${keys[@]}"); table; else echo "Ключи не найдены"; fi

# ---------- Docker ----------
title "Docker"
declare -A DPORT=()
if ! command -v docker >/dev/null; then echo "${D}Docker не установлен${N}"
elif ! docker info >/dev/null 2>&1; then echo "${D}Docker не запущен${N}"
else
  row Контейнер Образ Состояние "Порт сервера" "Порт контейнера" IPv4 IPv6 Снаружи Статус
  while IFS='|' read -r name img state; do
    st=остановлен; [ "$state" = running ] && st=работает
    declare -A a4=() a6=()
    while read -r cp _ host; do
      [ -n "$host" ] || continue
      key="${host##*:}/${cp#*/}|${cp%/*}"; a=${host%:*}
      [[ $a == *:* ]] && { [[ $a == \[* ]] || a="[$a]"; [[ -n ${a6[$key]:-} ]] && loopback "$a" || a6[$key]=$a; } \
        || { [[ -n ${a4[$key]:-} ]] && loopback "$a" || a4[$key]=$a; }
    done < <(docker port "$name" 2>/dev/null)
    n=0
    for key in $(printf '%s\n' "${!a4[@]}" "${!a6[@]}" | sort -u); do
      hp=${key%|*}; x=${a4[$key]:-нет}; y=${a6[$key]:-нет}; out=нет; s=OK
      for a in "$x" "$y"; do [ "$a" != нет ] && ! loopback "$a" && out=да; done
      [ $out = да ] && s=WARN
      DPORT[${hp#*/}/${hp%/*}]="$name $out"
      count $s; row "$name" "$img" $st "$hp" "${key#*|}" "$x" "$y" $out $s; n=1
    done
    if (( ! n )); then
      if [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$name" 2>/dev/null)" = host ]; then
        count WARN; row "$name" "$img" $st "режим host" - - - "см. UFW" WARN
      else row "$name" "$img" $st нет нет нет нет нет -; fi
    fi
    unset a4 a6
  done < <(docker ps -a --format '{{.Names}}|{{.Image}}|{{.State}}')
  if (( ${#ROWS[@]} > 1 )); then table; else ROWS=(); echo "Контейнеров нет"; fi
fi

# ---------- UFW ----------
title "UFW и порты"
U=''; command -v ufw >/dev/null && U=$(ufw status verbose 2>/dev/null)
on=0; grep -q '^Status: active' <<<"$U" && on=1
if (( on )); then echo "UFW включён. $(grep '^Default:' <<<"$U")"
else count WARN; echo "${Y}WARN: UFW выключен или не установлен${N}"; fi
declare -A ADDR=() SVC=()
while read -r proto _ _ _ addr _ proc; do
  key=$proto/${addr##*:}; a=${addr%:*}
  name=$(grep -o '"[^"]*"' <<<"$proc" | tr -d '"' | sort -u | paste -sd, -)
  [[ " ${ADDR[$key]:-} " == *" $a "* ]] || ADDR[$key]+="${ADDR[$key]:+ }$a"
  [[ ,${SVC[$key]:-}, == *",${name:-?},"* ]] || SVC[$key]+="${SVC[$key]:+,}${name:-?}"
done < <(ss -H -tulnp 2>/dev/null)
for key in "${!DPORT[@]}"; do [ -n "${ADDR[$key]:-}" ] || { ADDR[$key]=docker; SVC[$key]=docker; }; done
RULES=$(grep -E ' (ALLOW|LIMIT|DENY|REJECT)' <<<"$U" | grep -vE ' (ALLOW|LIMIT|DENY|REJECT) (OUT|FWD)' | sed -E 's/ \([^)]*\)//g; s/ {2,}/\t/g')
declare -A USED=()
row Порт Протокол Адрес Служба "Правило UFW" Откуда Статус
for key in $(printf '%s\n' "${!ADDR[@]}" | sort -t/ -k2n -k1); do
  proto=${key%/*}; port=${key#*/}; rule="нет правила"; from=закрыт; s=OK; ext=0
  for a in ${ADDR[$key]}; do loopback "$a" || ext=1; done
  while IFS=$'\t' read -r to act src; do
    [ -n "$to" ] || continue
    t=${to%/*}; tp=''; [[ $to == */* ]] && tp=${to#*/}
    [ -z "$tp" ] || [ "$tp" = "$proto" ] || continue
    hit=0
    for q in ${t//,/ }; do
      if [[ $q =~ ^([0-9]+):([0-9]+)$ ]]; then (( port >= BASH_REMATCH[1] && port <= BASH_REMATCH[2] )) && hit=1
      elif [ "$q" = "$port" ]; then hit=1; fi
    done
    (( hit )) || continue
    USED[$to]=1
    [ "$rule" = "нет правила" ] || continue
    case $act in ALLOW*|LIMIT*) rule=разрешён; from=$src;; *) rule=запрещён; from=$src;; esac
  done <<<"$RULES"
  if [[ $rule == "нет правила" && $U == *"allow (incoming)"* ]]; then from=отовсюду; s=WARN; fi
  (( on )) || { rule="UFW выключен"; from=отовсюду; s=WARN; }
  svc=${SVC[$key]}
  if [ -n "${DPORT[$key]:-}" ]; then
    read -r cn out <<<"${DPORT[$key]}"; svc="$svc ($cn)"
    [ "$out" = да ] && { from="отовсюду через Docker"; s=WARN; }
  fi
  (( ext )) || [ "${ADDR[$key]}" = docker ] || { rule="не нужно"; from="только сервер"; s=OK; }
  count $s; row "$port" "$proto" "${ADDR[$key]}" "$svc" "$rule" "$from" $s
done
while IFS=$'\t' read -r to act src; do
  [[ -n $to && $act == @(ALLOW|LIMIT)* && -z ${USED[$to]:-} ]] || continue
  count WARN; row "$to" - нет "нет службы" разрешён "$src" WARN
done < <(sort -u <<<"$RULES")
table

# ---------- Fail2ban ----------
title "Fail2ban"
human() { local t=$1; if (( t < 0 )); then echo навсегда; elif (( t >= 86400 )); then echo "$((t/86400)) д"
  elif (( t >= 3600 )); then echo "$((t/3600)) ч"; else echo "$((t/60)) мин"; fi; }
if ! command -v fail2ban-client >/dev/null; then count WARN; echo "${Y}WARN: не установлен${N}"
elif ! st=$(fail2ban-client status 2>/dev/null); then count WARN; echo "${Y}WARN: служба остановлена${N}"
else
  echo "Служба работает"
  jails=$(sed -n 's/.*Jail list:[[:space:]]*//p' <<<"$st" | tr ',' ' ')
  row Jail Порт Попыток Окно "Срок бана" Сейчас Всего Статус
  ips=(); sshd_jail=0
  for j in $jails; do
    js=$(fail2ban-client status "$j")
    act=$(fail2ban-client get "$j" actions 2>/dev/null | tail -n1 | cut -d, -f1)
    jp=$(fail2ban-client get "$j" action "$act" port 2>/dev/null); jp=${jp//\"/}
    s=OK
    if [ "$j" = sshd ]; then
      sshd_jail=1
      for p in $PORTS; do
        [[ ,$jp, == *",$p,"* || ( $p == 22 && ,$jp, == *,ssh,* ) ]] || s=WARN
      done
    fi
    count $s
    row "$j" "${jp:-?}" "$(fail2ban-client get "$j" maxretry)" "$(human "$(fail2ban-client get "$j" findtime)")" \
      "$(human "$(fail2ban-client get "$j" bantime)")" "$(sed -n 's/.*Currently banned:[[:space:]]*//p' <<<"$js")" \
      "$(sed -n 's/.*Total banned:[[:space:]]*//p' <<<"$js")" $s
    ips+=("$j: $(sed -n 's/.*Banned IP list:[[:space:]]*//p' <<<"$js")")
  done
  table
  (( ${#ips[@]} )) && { echo "Забанены сейчас:"; printf '  %s\n' "${ips[@]}"; }
  (( sshd_jail )) || { count WARN; echo "${Y}WARN: jail sshd выключен${N}"; }
fi

title "Итог"
echo "${G}OK: $NOK${N}   ${Y}WARN: $NWARN${N}   ${R}FAIL: $NFAIL${N}"
}
main "$@"
