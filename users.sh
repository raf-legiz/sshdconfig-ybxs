#!/usr/bin/env bash
# Пользователи и SSH-доступ. Запуск: users.sh [ssh]. Изменения только после подтверждения.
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
color() { case $1 in да) echo "$G";; нет) echo "$D";; esac; }
DENY=/etc/ssh/sshd_config.d/00-users-deny.conf
ME=${SUDO_USER:-$(logname 2>/dev/null || echo root)}

# ---------- сведения ----------
field()  { getent passwd "$1" | cut -d: -f"$2"; }
home_of(){ field "$1" 6; }
shell_of(){ field "$1" 7; }
manageable() { local id; id=$(id -u "$1" 2>/dev/null) || return 1; (( id >= 1000 && id != 65534 )); }
login_shell() { [[ ! $(shell_of "$1") =~ (nologin|false)$ ]]; }
pwstate() { case $(passwd -S "$1" 2>/dev/null | awk '{print $2}') in P) echo задан;; L) echo заблокирован;; NP) echo пустой;; *) echo '?';; esac; }
expired() { local e; e=$(getent shadow "$1" | cut -d: -f8); [[ -n $e ]] && (( e <= $(date +%s)/86400 )); }
groups_of() { id -Gn "$1" 2>/dev/null | tr ' ' '\n'; }
has_sudo() { groups_of "$1" | grep -qx sudo; }
effective() { sshd -T -C "user=$1,host=client,addr=203.0.113.1,laddr=127.0.0.1,lport=$(ssh_ports | cut -d' ' -f1)" 2>/dev/null; }
match() { local pat; while read -r pat; do pat=${pat%@*}; [[ -n $pat && $1 == $pat ]] && return 0; done <<<"$2"; return 1; }
lines() { awk -v k="$1" '$1==k{print $2}' <<<"$2"; }
allowed() { # разрешён ли вход по спискам sshd и оболочке
  local u=$1 U g ok al ag dg ing=0
  U=$(effective "$u"); [[ -n $U ]] || return 1
  login_shell "$u" || return 1
  expired "$u" && return 1
  match "$u" "$(lines denyusers "$U")" && return 1
  al=$(lines allowusers "$U"); [[ -n $al ]] && ! match "$u" "$al" && return 1
  dg=$(lines denygroups "$U"); ag=$(lines allowgroups "$U")
  for g in $(groups_of "$u"); do
    match "$g" "$dg" && return 1
    match "$g" "$ag" && ing=1
  done
  [[ -n $ag ]] && (( ! ing )) && return 1
  return 0
}
keyfile() { # первый AuthorizedKeysFile внутри домашнего каталога
  local u=$1 h f; h=$(home_of "$u")
  local -a fs; read -ra fs <<<"$(get authorizedkeysfile "$(effective "$u")")"
  for f in "${fs[@]:-.ssh/authorized_keys}"; do
    f=${f//%h/$h}; f=${f//%u/$u}; [[ $f == /* ]] || f=$h/$f
    [[ $f == "$h"/* ]] && { echo "$f"; return 0; }
  done
  return 1
}
# файлы пользователя читаются и пишутся от его имени (защита от подмены ссылкой)
as_user() { local u=$1; shift; runuser -u "$u" -- sh -c "$@"; }
read_keys() { local f; f=$(keyfile "$1") || return 0; as_user "$1" 'cat -- "$1" 2>/dev/null' _ "$f"; }
is_key() { ssh-keygen -lf - <<<"$1" >/dev/null 2>&1; }
nkeys() { local l n=0; while IFS= read -r l; do [[ $l != \#* ]] && is_key "$l" && ((n++)); done < <(read_keys "$1"); echo $n; }
ssh_ok() {
  allowed "$1" || return 1
  local U; U=$(effective "$1")
  [[ $(get pubkeyauthentication "$U") == yes ]] && (( $(nkeys "$1") > 0 )) && return 0
  [[ $(get passwordauthentication "$U") == yes && $(pwstate "$1") == задан ]]
}
guarded() { # true, если это администратор и другого администратора с входом по SSH нет
  local u=$1 o
  has_sudo "$u" || return 1
  for o in $(getent group sudo | cut -d: -f4 | tr , ' '); do
    [[ $o != "$u" ]] && ssh_ok "$o" && return 1
  done
  return 0
}

# ---------- вывод ----------
list_users() {
  local u id
  row "Пользователь" UID Группы Оболочка Пароль sudo SSH Ключей
  while IFS=: read -r u _ id _; do
    (( id >= 1000 && id != 65534 )) || continue
    row "$u" "$id" "$(groups_of "$u" | paste -sd, -)" "$(shell_of "$u")" "$(pwstate "$u")" \
      "$(has_sudo "$u" && echo да || echo нет)" "$(ssh_ok "$u" && echo да || echo нет)" "$(nkeys "$u")"
  done < <(getent passwd)
  table
}
pick_user() {
  ask "Имя пользователя: "; U_=$REPLY
  manageable "$U_" || { err "Нет такого пользователя или это служебная учётная запись (UID < 1000)."; return 1; }
}

# ---------- ключи ----------
add_key() {
  local u=$1 key f
  f=$(keyfile "$u") || { err "AuthorizedKeysFile вне домашнего каталога, измените вручную."; return 1; }
  ask "Открытый ключ одной строкой (пусто — отмена): "; key=$REPLY
  [[ -n $key ]] || return 1
  [[ $key =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\ [A-Za-z0-9+/=]+ ]] \
    && is_key "$key" || { err "Это не открытый ключ."; return 1; }
  echo "Ключ: $(ssh-keygen -lf - <<<"$key")"
  [[ $key == ssh-rsa* ]] && (( $(ssh-keygen -lf - <<<"$key" | cut -d' ' -f1) < 3072 )) && warn "RSA короче 3072 бит."
  confirm "Добавить ключ в $f для $u?" || return 1
  if read_keys "$u" | grep -qxF -- "$key"; then warn "Такой ключ уже есть."; return 0; fi
  printf '%s\n' "$key" | as_user "$u" 'umask 077; mkdir -p -- "$(dirname -- "$1")" &&
    { [ ! -s "$1" ] || [ -z "$(tail -c1 -- "$1")" ] || echo >>"$1"; } && cat >>"$1" && chmod 600 -- "$1"' _ "$f" \
    && echo "Ключ добавлен." || err "Не удалось записать ключ."
}
del_key() {
  local u=$1 f l i=0 n new
  f=$(keyfile "$u") || { err "AuthorizedKeysFile вне домашнего каталога."; return; }
  local -a all=() idx=()
  mapfile -t all < <(read_keys "$u")
  for l in "${!all[@]}"; do
    [[ ${all[l]} != \#* ]] && is_key "${all[l]}" || continue
    idx+=("$l"); echo "$((++i))) $(ssh-keygen -lf - <<<"${all[l]}")"
  done
  (( i )) || { echo "Ключей нет."; return; }
  ask "Номер ключа для удаления (0 — отмена): "; n=$REPLY
  [[ $n =~ ^[0-9]+$ ]] && (( n >= 1 && n <= i )) || return
  if (( i == 1 )) && { [[ $u == "$ME" ]] || guarded "$u"; }; then
    err "Нельзя удалить последний ключ у себя или у последнего администратора."; return
  fi
  confirm "Удалить ключ $n у $u?" || return
  unset "all[${idx[n-1]}]"
  new=$(printf '%s\n' "${all[@]}")
  printf '%s\n' "$new" | as_user "$u" 'umask 077; cp -p -- "$1" "$1.bak" && cat >"$1.new" && mv -f -- "$1.new" "$1"' _ "$f" \
    && echo "Удалено. Копия прежнего файла: $f.bak" || err "Не удалось изменить файл."
}

# ---------- доступ по SSH ----------
denied_list() { [[ -f $DENY ]] && awk '$1=="DenyUsers"{for(i=2;i<=NF;i++)print $i}' "$DENY"; }
reload_ssh() {
  local s
  for s in ssh sshd; do
    systemctl is-active --quiet "$s" 2>/dev/null && { systemctl reload "$s"; return; }
  done
  warn "Служба SSH не активна (возможно, запуск по сокету): настройка применится к новым подключениям."
}
write_deny() { # новое содержимое списка — имена через аргументы
  local bak had=0 u
  grep -qiE '^[[:space:]]*Include[[:space:]].*sshd_config\.d' /etc/ssh/sshd_config \
    || { err "sshd_config не подключает sshd_config.d — изменения не подействуют."; return 1; }
  sshd -t || { err "В конфигурации SSH уже есть ошибка, ничего не меняю."; return 1; }
  bak=$(mktemp); [[ -f $DENY ]] && { cp -p "$DENY" "$bak"; had=1; }
  if (( $# )); then
    ( umask 022; { echo "# Управляется users.sh"; for u in "$@"; do echo "DenyUsers $u"; done; } >"$DENY" )
  else rm -f "$DENY"; fi
  if ! sshd -t; then
    if (( had )); then cp -p "$bak" "$DENY"; else rm -f "$DENY"; fi
    rm -f "$bak"; err "sshd -t не прошёл, вернул прежний файл."; return 1
  fi
  rm -f "$bak"; reload_ssh
}
ssh_off() {
  local u=$1
  [[ $u != "$ME" ]] || { err "Нельзя отключить SSH себе."; return; }
  guarded "$u" && { err "Это последний администратор с доступом."; return; }
  confirm "Запретить $u вход по SSH ($DENY)?" || return
  local -a l; mapfile -t l < <( { denied_list; echo "$u"; } | sort -u )
  write_deny "${l[@]}" && echo "Вход запрещён. Уже открытые сессии не закрываются."
}
ssh_on() {
  local u=$1 cfg
  if denied_list | grep -qx "$u"; then
    confirm "Убрать $u из списка запрещённых?" || return
    local -a l; mapfile -t l < <(denied_list | grep -vx "$u")
    write_deny "${l[@]}" || return
  fi
  cfg=$(effective "$u")
  [[ -n $(lines allowusers "$cfg")$(lines allowgroups "$cfg") ]] && warn "Действуют AllowUsers/AllowGroups: возможно, нужно изменить и их."
  allowed "$u" || warn "Вход всё ещё закрыт: проверьте оболочку, срок учётной записи и списки в sshd_config."
  (( $(nkeys "$u") )) || { confirm "Ключей нет. Добавить?" && add_key "$u"; }
}

# ---------- учётные записи ----------
create_user() {
  local u sh
  ask "Имя нового пользователя: "; u=$REPLY
  [[ $u =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { err "Недопустимое имя."; return; }
  getent passwd "$u" >/dev/null && { err "Такой пользователь уже есть."; return; }
  ask "Оболочка [/bin/bash]: "; sh=${REPLY:-/bin/bash}
  grep -qxF -- "$sh" /etc/shells || { err "Оболочки нет в /etc/shells."; return; }
  local su=0; confirm "Дать sudo?" && su=1
  confirm "Создать $u (оболочка $sh, sudo: $( ((su)) && echo да || echo нет))?" || return
  useradd -m -s "$sh" "$u" || { err "useradd не выполнился."; return; }
  (( su )) && usermod -aG sudo "$u"
  confirm "Добавить SSH-ключ?" && add_key "$u"
  (( su )) && warn "Без пароля sudo работать не будет."
  confirm "Задать пароль?" && passwd "$u"
}
set_shell() {
  local u=$1
  ask "Новая оболочка: "
  grep -qxF -- "$REPLY" /etc/shells || [[ $REPLY == /usr/sbin/nologin ]] || { err "Недопустимая оболочка."; return; }
  [[ $REPLY =~ (nologin|false)$ ]] && { [[ $u == "$ME" ]] || guarded "$u"; } && { err "Это отрежет вам доступ."; return; }
  confirm "Сменить оболочку $u на $REPLY?" && usermod -s "$REPLY" "$u"
}
change_group() {
  local u=$1 op=$2 g cfg
  ask "Группа: "; g=$REPLY
  getent group -- "$g" >/dev/null || { err "Нет такой группы."; return; }
  cfg=$(effective "$u")
  if [[ $u == "$ME" ]] || guarded "$u"; then
    if [[ $op == del && $g == sudo ]]; then err "Нельзя забрать sudo у себя или последнего администратора."; return; fi
    if { [[ $op == del ]] && match "$g" "$(lines allowgroups "$cfg")"; } || { [[ $op == add ]] && match "$g" "$(lines denygroups "$cfg")"; }; then
      err "Изменение этой группы закроет доступ по SSH."; return
    fi
  fi
  [[ $op == add && ( $g == docker || $g == sudo || $g == root ) ]] && warn "Группа $g даёт права уровня root."
  if [[ $op == add ]]; then confirm "Добавить $u в $g?" && gpasswd -a "$u" "$g"
  else confirm "Убрать $u из $g?" && gpasswd -d "$u" "$g"; fi
}
lock_user() {
  local u=$1
  [[ $u != "$ME" ]] && ! guarded "$u" || { err "Нельзя заблокировать себя или последнего администратора."; return; }
  confirm "Заблокировать $u (пароль и вход по ключу)?" || return
  usermod -e 1 "$u" && { [[ $(pwstate "$u") != задан ]] || usermod -L "$u"; } && echo "Заблокирован."
  [[ $(get usepam "$(sshd -T 2>/dev/null)") == yes ]] || warn "UsePAM выключен: дополнительно отключите SSH этому пользователю."
}
unlock_user() {
  confirm "Разблокировать $1?" || return
  usermod -e '' "$1"
  usermod -U "$1" 2>/dev/null || warn "Пароль не разблокирован (вероятно, он не был задан)."
}
delete_user() {
  local u=$1 opt=()
  [[ $u != "$ME" && $u != root ]] && ! guarded "$u" || { err "Нельзя удалить root, себя или последнего администратора."; return; }
  confirm "Удалить и домашний каталог $(home_of "$u")?" && opt=(-r)
  ask "Для удаления повторите имя пользователя: "
  [[ $REPLY == "$u" ]] || { echo "Отменено."; return; }
  userdel "${opt[@]}" "$u" || { err "userdel не выполнился (есть запущенные процессы?)."; return; }
  echo "Удалён."
  if denied_list | grep -qx "$u"; then
    local -a l; mapfile -t l < <(denied_list | grep -vx "$u"); write_deny "${l[@]}"
  fi
}
edit_user() {
  pick_user || return
  local u=$U_
  printf '1) Дать sudo (добавить в группу)\n2) Убрать из группы (в т.ч. sudo)\n3) Оболочка\n4) Заблокировать\n5) Разблокировать\n6) Пароль\n7) Добавить ключ\n8) Удалить ключ\n0) Назад\n'
  ask "Выбор: "
  case $REPLY in
    1) change_group "$u" add;; 2) change_group "$u" del;; 3) set_shell "$u";;
    4) lock_user "$u";; 5) unlock_user "$u";; 6) confirm "Сменить пароль $u?" && passwd "$u";;
    7) add_key "$u";; 8) del_key "$u";;
  esac
}

command -v sshd >/dev/null || { err "sshd не найден."; exit 1; }
while true; do
  if [[ ${1:-} == ssh ]]; then
    title "SSH-доступ пользователей"; list_users
    printf '1) Показать ключи\n2) Подключить SSH\n3) Добавить ключ\n4) Удалить ключ\n5) Отключить SSH\n0) Назад\n'
    ask "Выбор: "; n=$REPLY
    [[ $n == 0 ]] && break
    [[ $n =~ ^[1-5]$ ]] && pick_user || continue
    case $n in
      1) read_keys "$U_" | while IFS= read -r l; do is_key "$l" && ssh-keygen -lf - <<<"$l"; done;;
      2) ssh_on "$U_";; 3) add_key "$U_";; 4) del_key "$U_";; 5) ssh_off "$U_";;
    esac
  else
    title "Пользователи"; list_users
    printf '1) Создать\n2) Редактировать\n3) Удалить\n0) Назад\n'
    ask "Выбор: "
    case $REPLY in 1) create_user;; 2) edit_user;; 3) pick_user && delete_user "$U_";; 0) break;; esac
  fi
done
}
main "$@"
