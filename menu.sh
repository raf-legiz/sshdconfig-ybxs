#!/usr/bin/env bash
# Главное меню. Запуск под root:
#   bash <(curl -fsSL https://raw.githubusercontent.com/raf-legiz/sshdconfig-ybxs/refs/heads/main/menu.sh)
# Всё внутри main: недокачанный файл не выполнится частично.
main() {
BASE=${BASE_URL:-https://raw.githubusercontent.com/raf-legiz/sshdconfig-ybxs/refs/heads/main}
[ "$(id -u)" -eq 0 ] || { echo "Запустите под root (sudo -i)."; exit 1; }
[ -t 0 ] || { echo "Нужен ввод с клавиатуры: используйте bash <(curl ...), а не curl | bash."; exit 1; }
command -v curl >/dev/null || { echo "Не найден curl."; exit 1; }
trap : INT   # Ctrl+C прерывает действие, но не меню

run() {
  local file=$1 code; shift
  if ! code=$(curl -fsSL "$BASE/$file") || [ -z "$code" ]; then
    echo "Не удалось загрузить $file, запуск отменён."; return
  fi
  bash -c "$code" "$file" "$@"
}

while true; do
  printf '\n1) Аудит безопасности\n2) Пользователи\n3) SSH-доступ пользователей\n4) Docker\n5) UFW и порты\n6) Fail2ban\n0) Выход\n'
  read -r -p "Выбор: " n || break
  case $n in
    1) run ssh-audit.sh ;;
    2) run users.sh ;;
    3) run users.sh ssh ;;
    4) run docker.sh ;;
    5) run ufw.sh ;;
    6) run fail2ban.sh ;;
    0) break ;;
    *) echo "Нет такого пункта." ;;
  esac
done
}
main "$@"
