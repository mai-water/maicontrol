#!/bin/bash
# Локальная проверка без root, сети и настоящих системных служб.
set -Eeuo pipefail
cd "$(dirname "$0")/.."
export NO_COLOR=1
source ./maicontrol.sh
TEST_AREA=$(mktemp -d)
export TEST_AREA
trap 'rm -rf -- "${TEST_AREA:?}"' EXIT
exec 3>&2
report_failure() {
    printf 'Ошибка теста в строке %s\n' "$1" >&3
    if [[ -f $TEST_AREA/output ]]; then cat "$TEST_AREA/output" >&3; fi
}
trap 'report_failure "$LINENO"' ERR
unset SSH_CONNECTION FAIL_COMMAND EDIT_PORT FAKE_UFW STOP_LOGS BUSY_PORT
BIN_DIR=$TEST_AREA/local
BACKUP_DIR=$TEST_AREA/backups
WORK=$TEST_AREA/work
SSH_CONFIG=$TEST_AREA/sshd_config
UFW_RULES=$TEST_AREA/before.rules
NODE_DIR=$TEST_AREA/node
LOG_ROOT=$TEST_AREA/log
ROTATE_CONFIG=$TEST_AREA/rotation
CALLS=$TEST_AREA/calls
OUT=$TEST_AREA/output
mkdir -p "$TEST_AREA/bin" "$WORK"
export PATH="$TEST_AREA/bin:/usr/bin:/bin"
for cmd in apt-get systemctl ufw sshd ss iptables-restore docker nano curl openssl chpasswd logrotate crontab; do
    install -m 755 tests/mock.sh "$TEST_AREA/bin/$cmd"
    [[ $(type -P "$cmd") == "$TEST_AREA/bin/$cmd" ]] || exit 1
done

check_line() {
    if ! grep -Fxq -- "$2" "$1"; then
        printf 'Нет ожидаемой строки: %s\n' "$2" >&2
        cat "$1" >&2
        exit 1
    fi
}

reject() {
    if "$@" > "$OUT" 2>&1; then
        printf 'Ожидалась ошибка: %s\n' "$*" >&2
        exit 1
    fi
}

pass() { printf 'OK  %s\n' "$1"; : > "$CALLS"; }

install_command ./maicontrol.sh maicontrol > "$OUT"
check_line "$OUT" 'Установлено! Запуск: maicontrol'
cmp ./maicontrol.sh "$BIN_DIR/maicontrol"
bash "$BIN_DIR/maicontrol" --preview > "$OUT"
[[ $(grep -Ec '^ +[0-9]+\) ' "$OUT") == 13 ]]
grep -Fq '12)  Проверить обновление скрипта' "$OUT"
if grep -Fq $'\e[' "$OUT"; then exit 1; fi
reject main --unknown
pass 'Установка, предпросмотр и проверка аргументов'

(
    export LC_ALL=C.UTF-8
    COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    grep -Fq 'без подтверждения' "$OUT"
    grep -Fq '██▄' "$OUT"
    [[ $(wc -l < "$OUT") -lt 24 && $(wc -L < "$OUT") -lt 80 ]]
    LC_ALL=C COLUMNS=80 LINES=24 show_menu </dev/null > "$TEST_AREA/menu-c"
    cmp "$OUT" "$TEST_AREA/menu-c"
    COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
    grep -Fq 'maicontrol' "$OUT"
    grep -Fq '· сразу' "$OUT"
    [[ $(wc -l < "$OUT") -lt 20 && $(wc -L < "$OUT") -lt 40 ]]
    for mode in xterm xterm-256color; do
        TERM=$mode set_palette
        [[ -n $highlight && $highlight != "$accent" ]]
        return_prompt <<< '' > "$OUT" 2>&1
        grep -Fq "${highlight} Вернуться в меню — Enter... ${reset}" "$OUT"
        [[ $(read_port 'Порт' 2222 <<< '' 2>/dev/null) == 2222 ]]
    done
)
pass 'Меню 80×24 и 40×20, подсветка Enter и чистый вывод без ANSI'

bash "$BIN_DIR/maicontrol" --help > "$OUT"
grep -q 'maicontrol uninstall' "$OUT"
grep -q 'maicontrol update' "$OUT"
reject main update extra

remote="$TEST_AREA/remote.sh"
installed="$BIN_DIR/maicontrol"
cp ./maicontrol.sh "$remote"
run_action 12 </dev/null > "$OUT" 2>&1
grep -Fq "У вас последняя версия maicontrol v$VERSION." "$OUT"
if grep -Fq '2 — да' "$OUT"; then exit 1; fi
cmp "$installed" ./maicontrol.sh
FAIL_COMMAND=$(grep '^curl ' "$CALLS") reject update_maicontrol cli
grep -Fq 'Текущая версия сохранена' "$OUT"
sed 's/^VERSION=.*/VERSION=invalid/' ./maicontrol.sh > "$remote"
reject update_maicontrol cli
sed '$d' ./maicontrol.sh > "$remote"
reject update_maicontrol cli
printf '#!/bin/bash\nVERSION=9.0.0\nmain() {\n# maicontrol EOF\n' > "$remote"
reject update_maicontrol cli
cmp "$installed" ./maicontrol.sh
pass 'Актуальная версия, ошибка загрузки, неверная версия, обрыв и ошибка синтаксиса'

sed 's/^VERSION=.*/VERSION=1.9.0/' ./maicontrol.sh > "$installed"
cp "$installed" "$TEST_AREA/old"
sed 's/^VERSION=.*/VERSION=1.10.0/' ./maicontrol.sh > "$remote"
menu_loop <<< $'12\n1\n\n0' > "$OUT" 2>&1
grep -Fq 'Доступно обновление maicontrol v1.9.0 → v1.10.0.' "$OUT"
grep -Fq 'Обновление пропущено.' "$OUT"
cmp "$installed" "$TEST_AREA/old"
(
    # Имитируем обновление из другой сессии, пока открыто подтверждение.
    # shellcheck disable=SC2329 # Вызывается из update_maicontrol.
    confirm() { sed 's/^VERSION=.*/VERSION=2.0.0/' ./maicontrol.sh > "$BIN_DIR/maicontrol"; }
    reject run_action 12
    [[ $(script_version "$installed") == 2.0.0 ]]
)
cp "$TEST_AREA/old" "$installed"
mkdir "$TEST_AREA/blocked"
install -m 755 tests/mock.sh "$TEST_AREA/blocked/mv"
PATH="$TEST_AREA/blocked:$PATH" reject update_maicontrol cli
grep -q '^mv ' "$CALLS"
cmp "$installed" "$TEST_AREA/old"
update_maicontrol cli </dev/null > "$OUT" 2>&1
cmp "$installed" "$remote"
[[ -x $installed && $(bash "$installed" --version) == 'maicontrol 1.10.0' ]]
[[ $reload_menu == no ]]
cp "$TEST_AREA/old" "$remote"
update_maicontrol cli </dev/null > "$OUT" 2>&1
grep -Fq 'Оставляю более новую локальную версию v1.10.0' "$OUT"
[[ $(script_version "$installed") == 1.10.0 ]]
pass 'Отказ от обновления, ошибка замены, автоматическая установка и защита от отката'

cat > "$remote" <<'UPDATE'
#!/bin/bash
VERSION=1.11.0
main() {
    echo "Новое меню $VERSION"
}
main "$@"
# maicontrol EOF
UPDATE
mkdir "$TEST_AREA/restart"
(WORK="$TEST_AREA/restart" menu_loop <<< $'12\n2\n\n') > "$OUT" 2>&1
grep -Fq 'Вернуться в меню — Enter...' "$OUT"
grep -Fq 'Новое меню 1.11.0' "$OUT"
[[ ! -e $TEST_AREA/restart ]]
cmp "$installed" "$remote"
pass 'Установка из пункта 12 и открытие новой версии по Enter'

echo 'keep' > "$BIN_DIR/keep"
reject main uninstall keep
[[ -s $BIN_DIR/maicontrol ]]
uninstall_command > "$OUT"
[[ ! -e $BIN_DIR/maicontrol && -s ./maicontrol.sh ]]
uninstall_command > "$OUT"
check_line "$BIN_DIR/keep" 'keep'
pass 'Удаление только команды maicontrol и повторное удаление'

run_action 1 </dev/null > "$OUT" 2>&1
check_line "$OUT" 'Пароль успешно изменен!'
check_line "$OUT" 'abc1234567890ABC'
[[ $(grep -c 'abc1234567890ABC' "$OUT") == 1 ]]
if grep -Fq '2 — да' "$OUT"; then exit 1; fi
check_line "$TEST_AREA/password" 'root:abc1234567890ABC'
FAIL_COMMAND='openssl rand -base64 24' reject run_action 1 </dev/null
[[ $(grep -c '^chpasswd ' "$CALLS") == 1 ]]
FAIL_COMMAND='chpasswd ' reject run_action 1 </dev/null
if grep -Eq 'abc1234567890ABC|Пароль успешно' "$OUT"; then exit 1; fi
pass 'Пароль без подтверждения, сбой генератора и отказ chpasswd'

run_action 2 <<< 1 > "$OUT" 2>&1
check_line "$CALLS" 'apt-get dist-upgrade -y'
check_line "$CALLS" 'apt-get autoremove -y'
if grep -q reboot "$CALLS"; then exit 1; fi
run_action 2 <<< 2 > "$OUT" 2>&1
check_line "$CALLS" 'systemctl reboot'
FAIL_COMMAND='apt-get update' reject run_action 2 <<< 2
[[ $(grep -c reboot "$CALLS") == 1 ]]
pass 'Обновление, выбор перезагрузки и остановка при ошибке'

echo 'Port 22' > "$SSH_CONFIG"
EDIT_PORT=invalid reject run_action 3 <<< 2
check_line "$SSH_CONFIG" 'Port 22'
EDIT_PORT=2222 BUSY_PORT=yes reject run_action 3 <<< 2
check_line "$SSH_CONFIG" 'Port 22'
if grep -q '^ufw allow' "$CALLS"; then exit 1; fi
EDIT_PORT=2222 FAIL_COMMAND='systemctl restart ssh' reject run_action 3 <<< 2
check_line "$SSH_CONFIG" 'Port 22'
EDIT_PORT=2222 run_action 3 <<< 2 > "$OUT" 2>&1
check_line "$SSH_CONFIG" 'Port 2222'
check_line "$CALLS" 'ufw allow 2222/tcp'
check_line "$CALLS" 'systemctl restart ssh.socket'
check_line "$CALLS" 'systemctl restart ssh'
pass 'Проверка SSH, возврат к копии при сбое, смена порта с ssh.socket'

valid_port 1 && valid_port 65535
for value in 0 65536 08 -3 1x '22;exit' ''; do reject valid_port "$value"; done
valid_panel_ipv4 192.0.2.45
valid_panel_ipv4 10.1.0.254
for value in '' 0.0.0.0 127.0.0.1 224.1.2.3 256.0.0.1 10.0.1 01.2.3.4 10.0.1.2/8 'any' '1.2.3.4;exit'; do
    reject valid_panel_ipv4 "$value"
done
reject run_action 4 <<< $'\n3000\nany'
if grep -q '^ufw ' "$CALLS"; then exit 1; fi
pass 'Проверка IP панели и отмена при отсутствии корректного адреса'
SSH_CONNECTION='192.0.2.1 40000 192.0.2.2 22' run_action 4 \
    <<< $'\n0\n443\n2222\n3000\n0.0.0.0/0\n192.0.2.45\n2\n2' > "$OUT" 2>&1
grep '^ufw ' "$CALLS" > "$WORK/actual"
cat > "$WORK/expected" <<'RULES'
ufw allow 2222/tcp
ufw allow 22/tcp
ufw allow 443/tcp
ufw allow from 192.0.2.45 proto tcp to any port 3000
ufw allow 80/tcp
ufw deny out 25/tcp
ufw deny out 465/tcp
ufw deny out 587/tcp
ufw --force enable
ufw status numbered
RULES
diff -u "$WORK/expected" "$WORK/actual"
FAIL_COMMAND='ufw allow 2222/tcp' reject run_action 4 <<< $'\n3000\n192.0.2.45\n2'
[[ $(grep -c 'ufw --force enable' "$CALLS") == 1 ]]
pass 'Валидация портов, правила UFW, порядок включения и защита SSH'

run_action 6 <<< $'1\n2' > "$OUT" 2>&1
echo '0 3 * * 3 /usr/bin/backup' >> "$TEST_AREA/installed-cron"
echo '0 4 * * * /sbin/reboot' >> "$TEST_AREA/installed-cron"
run_action 6 <<< $'1\n2' > "$OUT" 2>&1
run_action 6 <<< $'1\n2' > "$OUT" 2>&1
[[ $(grep -c 'apt-get upgrade' "$TEST_AREA/installed-cron") == 1 ]]
[[ $(grep -c '/sbin/reboot' "$TEST_AREA/installed-cron") == 1 ]]
check_line "$TEST_AREA/installed-cron" '15 3 * * 2 /sbin/reboot'
run_action 6 <<< $'1\n1' > "$OUT" 2>&1
check_line "$TEST_AREA/installed-cron" '0 3 * * 3 /usr/bin/backup'
if grep -q 'reboot' "$TEST_AREA/installed-cron"; then exit 1; fi
FAIL_COMMAND='crontab -l' reject run_action 6 <<< $'1\n1'
check_line "$TEST_AREA/installed-cron" '0 3 * * 3 /usr/bin/backup'
pass 'Пустой crontab, повтор, отключение ребута, чужие задания и ошибка чтения'

run_action 7 > "$OUT" 2>&1
check_line "$CALLS" 'docker compose config -q'
check_line "$CALLS" 'docker compose up -d'
check_line "$CALLS" 'docker compose logs -f -t'
pass 'Установка RemnaNode с существующим Docker'

(
    # Имитируем чистую систему, сохраняя заглушки в PATH.
    has() {
        case "$1" in
            curl) grep -Fxq 'apt-get install -y curl' "$CALLS" ;;
            docker) grep -Fxq 'mock installer' "$CALLS" ;;
            *) command -v "$1" >/dev/null 2>&1 ;;
        esac
    }
    run_action 7 <<< 2 > "$OUT" 2>&1
)
check_line "$CALLS" 'apt-get install -y curl'
grep -Fq 'Команда curl не найдена.' "$OUT"
grep -Fq 'Начинаю установку пакета curl...' "$OUT"
grep -Fq 'Пакет curl установлен.' "$OUT"
grep -Fq 'Начинаю установку Docker...' "$OUT"
check_line "$CALLS" 'mock installer'
check_line "$CALLS" 'docker compose up -d'
pass 'Установка RemnaNode без curl и Docker'

run_action 5 <<< 1 > "$OUT" 2>&1
check_line "$CALLS" 'docker compose down'
if grep -Eq 'pull|logs' "$CALLS"; then exit 1; fi
STOP_LOGS=yes run_action 5 <<< 2 > "$OUT" 2>&1
check_line "$CALLS" 'docker compose pull'
check_line "$CALLS" 'docker compose logs -f'
FAIL_COMMAND='docker compose pull' reject run_action 5 <<< 2
check_line "$CALLS" 'docker compose up -d --pull never'
pass 'Оба перезапуска, Ctrl+C и сбой pull'

mkdir -p "$LOG_ROOT/remnanode"
echo demo > "$LOG_ROOT/remnanode/demo.log.gz"
echo demo > "$LOG_ROOT/service.log"
run_action 8 <<< 1 > "$OUT" 2>&1
check_line "$ROTATE_CONFIG" '    size 50M'
check_line "$ROTATE_CONFIG" '    rotate 5'
[[ -s $LOG_ROOT/remnanode/demo.log.gz ]]
run_action 8 <<< $'2\n' > "$OUT" 2>&1
[[ ! -e $LOG_ROOT/remnanode/demo.log.gz && -s $LOG_ROOT/service.log ]]
run_action 8 <<< $'2\nCLEAR /var/log' > "$OUT" 2>&1
[[ -f $LOG_ROOT/service.log && ! -s $LOG_ROOT/service.log ]]
pass 'Ротация и два подтверждения очистки на временных файлах'

run_action 9 > "$OUT" 2>&1
check_line "$OUT" 'Установлено! Запуск: multitest'
[[ -s $BIN_DIR/multitest ]]
cp "$BIN_DIR/multitest" "$WORK/saved"
FAIL_COMMAND=$(grep '^curl ' "$CALLS") reject run_action 9
cmp "$BIN_DIR/multitest" "$WORK/saved"
run_action 10 <<< 2 > "$OUT" 2>&1
check_line "$CALLS" 'mock installer'
check_line "$CALLS" 'systemctl --no-pager status tblocker'
pass 'Установщики multitest и tblocker без сетевых обращений'

cat > "$UFW_RULES" <<'BEFORE'
*filter
# ok icmp codes for INPUT
-A ufw-before-input -p icmp --icmp-type echo-request -j ACCEPT

# ok icmp code for FORWARD
-A ufw-before-forward -p icmp --icmp-type time-exceeded -j ACCEPT

# other
-A ufw-before-input -p icmp --icmp-type echo-reply -j ACCEPT
COMMIT
BEFORE
cp "$UFW_RULES" "$WORK/original"
FAKE_UFW=inactive reject run_action 11 <<< 2
FAIL_COMMAND='ufw reload' reject run_action 11 <<< 2
cmp "$WORK/original" "$UFW_RULES"
run_action 11 <<< 2 > "$OUT" 2>&1
run_action 11 <<< 2 > "$OUT" 2>&1
[[ $(grep -c 'source-quench' "$UFW_RULES") == 1 ]]
[[ $(grep -c 'DROP' "$UFW_RULES") == 3 ]]
check_line "$UFW_RULES" '-A ufw-before-input -p icmp --icmp-type echo-reply -j ACCEPT'
echo 'unrecognized' > "$UFW_RULES"
reject run_action 11 <<< 2
check_line "$UFW_RULES" 'unrecognized'
pass 'Изменение только двух блоков ICMP, повтор и откат UFW'

menu_loop <<< $'1\n\n2\n1\n\n42\n\n0' > "$OUT" 2>&1
[[ $(grep -Fc 'Вернуться в меню — Enter...' "$OUT") == 3 ]]
[[ $(grep -Fc 'Выберите пункт [0–12]' "$OUT") == 4 ]]
grep -Fq '1  /  Сменить пароль root' "$OUT"
grep -Fq '2  /  Обновить систему' "$OUT"
grep -Fq 'Обновляю списки пакетов...' "$OUT"
[[ $(grep -c '^chpasswd ' "$CALLS") == 1 ]]
pass 'Заголовок выбранного действия, возврат после успеха и ошибки, выход'
