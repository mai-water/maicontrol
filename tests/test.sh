#!/bin/bash
# Локальная проверка без root, сети и настоящих системных служб.
set -Eeuo pipefail
cd "$(dirname "$0")/.."
export NO_COLOR=1 LC_ALL=C.UTF-8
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
unset SSH_CONNECTION FAIL_COMMAND FAKE_UFW STOP_LOGS BUSY_PORT FAIL_STAGED MISSING_LISTENER UFW_REPLY
unset SSH_CLIENT IGNORE_IFACE
unset FAKE_DOCKER FAKE_SERVICE FAKE_PASSWD IGNORE_BBR EXPECT_COMPOSE_FILE
BIN_DIR=$TEST_AREA/local
BACKUP_DIR=$TEST_AREA/backups
STATE_DIR=$TEST_AREA/state
AUTO_DIR=$TEST_AREA/systemd
APT_STATE=$TEST_AREA/apt
WORK=$TEST_AREA/work
SSH_CONFIG=$TEST_AREA/sshd_config
UFW_RULES=$TEST_AREA/before.rules
BBR_RULES=$TEST_AREA/sysctl.d/99-zz-maicontrol-bbr-cake.conf
IPV6_CONF=$TEST_AREA/ipv6
IPV6_RULES=$TEST_AREA/sysctl.d/99-zz-maicontrol-ipv6.conf
IPV6_UNIT=$TEST_AREA/systemd/maicontrol-ipv6.service
NODE_DIR=$TEST_AREA/node
LOG_ROOT=$TEST_AREA/log
ROTATE_CONFIG=$TEST_AREA/rotation
CALLS=$TEST_AREA/calls
OUT=$TEST_AREA/output
mkdir -p "$TEST_AREA/bin" "$WORK"
export PATH="$TEST_AREA/bin:/usr/bin:/bin"
for cmd in apt apt-get systemctl sysctl modprobe ufw sshd ss iptables-restore docker nano curl openssl passwd chpasswd logrotate crontab; do
    install -m 755 tests/mock.sh "$TEST_AREA/bin/$cmd"
    [[ $(type -P "$cmd") == "$TEST_AREA/bin/$cmd" ]] || exit 1
done
echo cubic > "$TEST_AREA/cc"
echo fq_codel > "$TEST_AREA/queue"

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

# Второй ноль должен закрыть главное меню, не попасть в повторный вопрос или паузу.
check_cancel() (
    local end
    # Не смешиваем чтение статусов при отрисовке меню с вызовами самого действия.
    # shellcheck disable=SC2329,SC2317
    show_menu() { :; }
    {
        menu_loop > "$OUT" 2>&1
        read -r end
    } <<< "$1"$'\n'"${2-0}"$'\n0\nend'
    [[ $end == end && $(grep -Fc 'Выберите пункт [0–15, A]: ' "$OUT") == 2 ]]
    grep -Fq '0 — отмена' "$OUT"
    if grep -Eq 'Вернуться в меню|Действие не завершено|Нужен номер порта' "$OUT"; then exit 1; fi
)

# Проверяем команды установки из README без запуска APT, curl или установщика.
awk '/^### Запуск$/ { exit } /^```bash$/ { code=1; next } /^```$/ { code=0 } code' README.md > "$WORK/install-examples"
[[ $(grep -c '^ *curl .*--connect-timeout 10 --max-time 45 ' "$WORK/install-examples") == 2 ]]
bash -n "$WORK/install-examples"
pass 'Синтаксис обоих вариантов установки из README и ограничения времени загрузки'

install_command ./maicontrol.sh maicontrol > "$OUT" 2>&1
grep -Fq 'Проверяю файл и устанавливаю maicontrol...' "$OUT"
check_line "$OUT" 'Установлено! Запуск: maicontrol'
reject install_command "$TEST_AREA/absent.sh" maicontrol
grep -Fq 'Не удалось установить maicontrol' "$OUT"
cmp ./maicontrol.sh "$BIN_DIR/maicontrol"
bash "$BIN_DIR/maicontrol" --preview > "$OUT"
[[ $(grep -Ec '^ +[0-9]+\) ' "$OUT") == 16 ]]
grep -Fq '14)  Обновление скрипта' "$OUT"
grep -Fq '12)  Включить BBR + CAKE' "$OUT"
grep -Fq '13)  Отключить IPv6' "$OUT"
check_line "$OUT" '  15)  Удалить maicontrol'
if grep -Fq $'\e[' "$OUT"; then exit 1; fi
reject main --unknown
pass 'Установка, предпросмотр и проверка аргументов'

check_menu_tail() {
    # Переключатель, обновление и удаление идут одним блоком.
    check_line "$OUT" '  15)  Удалить maicontrol'
    awk '
        /[0-9]+\)  / {previous = last; last = $1}
        /A\)  Автообновление скрипта/ {gap = (prev_line == "" && last == "13)"); toggle = NR}
        /14\)  Обновление скрипта/ {gap = (gap && NR == toggle + 1); update = NR}
        /15\)  Удалить maicontrol/ {item = $1; together = (NR == update + 1)}
        {prev_line = $0}
        END {exit !(gap && together && item == previous && last == "0)")}
    ' "$OUT"
}

(
    COLUMNS=100 LINES=32 show_menu </dev/null > "$OUT"
    check_menu_tail
    COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    check_menu_tail
    grep -Fq 'Пароль задан' "$OUT"
    grep -Fq '██▄' "$OUT"
    [[ $(wc -l < "$OUT") -lt 24 && $(wc -L < "$OUT") -lt 80 ]]
    LC_ALL=C COLUMNS=80 LINES=24 show_menu </dev/null > "$TEST_AREA/menu-c"
    cmp "$OUT" "$TEST_AREA/menu-c"
    COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
    check_menu_tail
    grep -Fq 'maicontrol' "$OUT"
    grep -Fq '· задан' "$OUT"
    [[ $(wc -l < "$OUT") -lt 20 && $(wc -L < "$OUT") -lt 40 ]]
    for mode in xterm xterm-256color; do
        TERM=$mode set_palette
        COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
        grep -Fq "${green}13)${reset}  Отключить IPv6" "$OUT"
        check_line "$OUT" "  ${red}15)  Удалить maicontrol${reset}"
        grep -Fq 'Сейчас · cubic + fq_codel' "$OUT"
        COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
        check_line "$OUT" "  ${red}15)  Удалить maicontrol${reset}"
        return_prompt <<< '' > "$OUT" 2>&1
        [[ $(tail -n 1 "$OUT") == "  ${green}❯  ${bold}${accent}Вернуться в меню — Enter${reset}: " ]]
        if grep -Eq '(\[|;)(4[0-9]|10[0-7])(;|m)' "$OUT"; then exit 1; fi
        [[ $(read_port 'Порт' 2222 <<< '' 2>/dev/null) == 2222 ]]
        [[ $(read_port 'Введите новый порт' 2222 <<< '' 2>"$OUT") == 2222 ]]
        [[ $(tail -n 1 "$OUT") == '  Введите новый порт [2222]: ' ]]
    done
)
pass 'Меню 80×24 и 40×20, подсветка Enter и чистый вывод без ANSI'

menu_loop <<< 0 > "$OUT" 2>&1
[[ $(tail -n 1 "$OUT") == '  ❯ Выберите пункт [0–15, A]: ' ]]
for item in 2 5; do
    reject run_action "$item" <<< 0
    [[ $(tail -n 1 "$OUT") == '  Выберите режим: ' ]]
done
reject run_action 6 <<< 0
[[ $(tail -n 1 "$OUT") == '  Выберите действие: ' ]]
reject run_action 2 <<< $'9\n0'
[[ $(tail -n 1 "$OUT") == '  Выберите режим: ' ]]
[[ $(grep -Fc 'Выберите режим: ' "$OUT") == 2 ]]
pass 'Двоеточие и пробел в меню, подменю и при повторном вводе режима'

printf 'Port 22\n' > "$SSH_CONFIG"
for item in 2 4 5 6; do check_cancel "$item"; done
check_cancel 2 $'9\n0'
reject run_action 2 </dev/null
check_cancel 6 ''
check_cancel 4 $'22\n0'
check_cancel 4 $'22\n3000\n0'
if grep -Fvx "sshd -T -f $SSH_CONFIG" "$CALLS"; then exit 1; fi
[[ ! -e $ROTATE_CONFIG && ! -e $NODE_DIR && ! -e $LOG_ROOT ]]
cmp ./maicontrol.sh "$BIN_DIR/maicontrol"
pass 'Отмена до запуска, в подменю, при настройке cron и на каждом шаге UFW'

check_ufw_prompts() {
    local SSH_CONFIG="$TEST_AREA/ufw-sshd_config"
    printf 'Port 77\n' > "$SSH_CONFIG"
    reject run_action 4 <<< 0
    [[ $(tail -n 2 "$OUT") == $'  ❯ Enter — принять порт в скобках  0 — отмена\n  Введите порт SSH [77]: ' ]]
    SSH_CONNECTION='192.0.2.1 40000 192.0.2.2 22' reject run_action 4 <<< $'\n0'
    grep -Fq 'Для старой сессии порт 22 заново не открою.' "$OUT"
    [[ $(tail -n 1 "$OUT") == '  Введите порт RemnaNode: ' ]]
    reject run_action 4 <<< $'\n5554\n0'
    [[ $(tail -n 1 "$OUT") == *'  Введите IPv4-адрес панели Remnawave: ' ]]
    [[ $(grep -Fc '0 — отмена' "$OUT") == 1 ]]
    FAIL_COMMAND="sshd -T -f $SSH_CONFIG" reject run_action 4 <<< 0
    [[ $(tail -n 2 "$OUT") == $'  ❯ 0 — отмена\n  Введите порт SSH: ' ]]
    if grep -q '^ufw ' "$CALLS"; then exit 1; fi
}
check_ufw_prompts
pass 'UFW показывает подсказку один раз и оставляет курсор после двоеточия во всех трёх полях'

bash "$BIN_DIR/maicontrol" --help > "$OUT"
grep -q 'maicontrol uninstall' "$OUT"
grep -q 'maicontrol update' "$OUT"
reject main update extra

remote="$TEST_AREA/remote.sh"
installed="$BIN_DIR/maicontrol"
cp ./maicontrol.sh "$remote"
run_action 14 </dev/null > "$OUT" 2>&1
grep -Fq "У вас последняя версия maicontrol v$VERSION." "$OUT"
update_menu_item > "$WORK/update-state"
grep -Fq 'актуальна' "$WORK/update-state"
if grep -Fq '0 — отмена' "$OUT"; then exit 1; fi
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
(
    # Имитируем параллельное обновление во время скачивания.
    # shellcheck disable=SC2329,SC2317 # Вызывается из update_maicontrol.
    download_script() {
        cp "$remote" "$2"
        sed 's/^VERSION=.*/VERSION=2.0.0/' ./maicontrol.sh > "$BIN_DIR/maicontrol"
    }
    reject run_action 14 </dev/null
    [[ $(script_version "$installed") == 2.0.0 ]]
    grep -Fq 'версия изменилась' "$OUT"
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
[[ ${menu_next:-continue} == continue ]]
cp "$TEST_AREA/old" "$remote"
update_maicontrol cli </dev/null > "$OUT" 2>&1
grep -Fq 'Оставляю более новую локальную версию v1.10.0' "$OUT"
[[ $(script_version "$installed") == 1.10.0 ]]
pass 'Параллельное обновление, ошибка замены, автоматическая установка и защита от отката'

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
(WORK="$TEST_AREA/restart" menu_loop <<< $'14\n\n') > "$OUT" 2>&1
if grep -Fq 'Ваш ответ:' "$OUT"; then exit 1; fi
grep -Fq 'Вернуться в меню — Enter: ' "$OUT"
grep -Fq 'Новое меню 1.11.0' "$OUT"
[[ ! -e $TEST_AREA/restart ]]
cmp "$installed" "$remote"
pass 'Установка из пункта 14 и открытие новой версии по Enter'

mkdir "$TEST_AREA/background"
(WORK="$TEST_AREA/background" COLUMNS=100 LINES=30 menu_loop <<< $'14\n\n') > "$OUT" 2>&1
grep -Fq 'Установлена v1.11.0' "$OUT"
grep -Fq 'Новое меню 1.11.0' "$OUT"
[[ ! -e $TEST_AREA/background ]]
cmp "$installed" "$remote"
(
    echo '# local edit' >> "$installed"
    reject run_action 14
    [[ ${menu_next:-continue} == continue && $last_update_check == error ]]
)
cp "$remote" "$installed"
pass 'Повторное открытие меню после автообновления и защита от запуска изменённого файла'

echo 'keep' > "$BIN_DIR/keep"
[[ $(auto_update_state) == off ]]
menu_loop <<< $'a\n\n0' > "$OUT" 2>&1
grep -Fq 'Включено · ежедневно' "$OUT"
[[ $(auto_update_state) == on ]]
check_line "$AUTO_DIR/$AUTO_UNIT.timer" 'OnCalendar=daily'
check_line "$AUTO_DIR/$AUTO_UNIT.timer" 'Persistent=true'
check_line "$AUTO_DIR/$AUTO_UNIT.service" "ExecStart=$installed update"
if grep -Eq '^(curl|apt-get) ' "$CALLS"; then exit 1; fi
if [[ $OSTYPE == linux* ]] && has systemd-analyze; then
    systemd-analyze --man=no verify "$AUTO_DIR/$AUTO_UNIT.timer" "$AUTO_DIR/$AUTO_UNIT.service"
fi
run_action A </dev/null > "$OUT" 2>&1
[[ $(auto_update_state) == off && ! -s $TEST_AREA/auto-active ]]
check_line "$CALLS" 'systemctl disable --now maicontrol-update.timer'
check_line "$CALLS" 'systemctl stop maicontrol-update.service'
cmp "$installed" "$remote"
pass 'Автообновление выключено по умолчанию, переключается и использует системный таймер'

echo custom > "$AUTO_DIR/$AUTO_UNIT.timer"
reject run_action A </dev/null
check_line "$AUTO_DIR/$AUTO_UNIT.timer" custom
[[ ! -s $CALLS ]]
mv "$AUTO_DIR/$AUTO_UNIT.timer" "$TEST_AREA/other-timer"
FAIL_COMMAND='systemctl enable --now maicontrol-update.timer' reject run_action A </dev/null
[[ $(auto_update_state) == off ]]
FAIL_COMMAND='systemctl daemon-reload' reject run_action A </dev/null
[[ $(auto_update_state) == off ]]
pass 'Таймер сохраняет чужие файлы и отменяет изменения при ошибках systemd'

mkdir -p "$TEST_AREA/blocked-delete/maicontrol"
BIN_DIR="$TEST_AREA/blocked-delete" menu_loop <<< $'15\n\n0' > "$OUT" 2>&1
grep -Fq 'Действие не завершено' "$OUT"
grep -Fq 'Вернуться в меню — Enter: ' "$OUT"
run_action A </dev/null > "$OUT" 2>&1
echo busy > "$TEST_AREA/auto-running"
FAIL_COMMAND='systemctl stop maicontrol-update.service' reject run_action 15 </dev/null
[[ -s $installed && -s $TEST_AREA/auto-running ]]
menu_loop <<< 15 > "$OUT" 2>&1
grep -Fq '15  /  Удалить maicontrol' "$OUT"
grep -Fq 'maicontrol удалён' "$OUT"
if grep -Eq 'Вернуться в меню|Ваш ответ:' "$OUT"; then exit 1; fi
[[ $(grep -Fc 'Выберите пункт [0–15, A]: ' "$OUT") == 1 ]]
[[ $(auto_update_state) == off && ! -s $TEST_AREA/auto-running ]]
[[ ! -e $installed && -s ./maicontrol.sh ]]
check_line "$BIN_DIR/keep" 'keep'
reject run_action A </dev/null
pass 'Пункт 15 без подтверждения, остановка фоновой установки до удаления и выход из меню'

install_command ./maicontrol.sh maicontrol > "$OUT" 2>&1
reject main uninstall keep
[[ -s $BIN_DIR/maicontrol ]]
run_action A </dev/null > "$OUT" 2>&1
uninstall_command > "$OUT"
[[ ! -e $BIN_DIR/maicontrol && -s ./maicontrol.sh && $(auto_update_state) == off ]]
uninstall_command > "$OUT"
check_line "$BIN_DIR/keep" 'keep'
pass 'Удаление только команды maicontrol и повторное удаление'

run_action 1 </dev/null > "$OUT" 2>&1
check_line "$OUT" 'Пароль успешно изменен!'
check_line "$OUT" '  ┃  Новый пароль: abc1234567890ABC'
[[ $(grep -c 'abc1234567890ABC' "$OUT") == 1 ]]
if grep -Fq '2 — да' "$OUT"; then exit 1; fi
check_line "$TEST_AREA/password" 'root:abc1234567890ABC'
FAIL_COMMAND='openssl rand -base64 24' reject run_action 1 </dev/null
[[ $(grep -c '^chpasswd ' "$CALLS") == 1 ]]
FAIL_COMMAND='chpasswd ' reject run_action 1 </dev/null
if grep -Eq 'abc1234567890ABC|Пароль успешно|Новый пароль:' "$OUT"; then exit 1; fi
(
    TERM=xterm-256color set_palette
    run_action 1 </dev/null > "$OUT" 2>&1
    grep -Fq "${accent}Новый пароль:${reset} ${bold}abc1234567890ABC${reset}" "$OUT"
    [[ $(grep -Fc 'abc1234567890ABC' "$OUT") == 1 ]]
)
pass 'Смена пароля сразу после выбора, сбой генератора и отказ chpasswd'

mkdir -p "$APT_STATE/lists" "$APT_STATE/periodic"
COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
grep -Fq 'Нет списков APT' "$OUT"
echo data > "$APT_STATE/lists/demo_Packages.lz4"
touch -d '2 days ago' "$APT_STATE/lists"
system_menu_item > "$OUT"
grep -Fq 'Списки APT устарели' "$OUT"
touch "$APT_STATE/periodic/update-success-stamp"
system_menu_item > "$OUT"
grep -Fq 'Система обновлена' "$OUT"
FAIL_COMMAND='apt list --upgradable' system_menu_item > "$OUT"
grep -Fq 'Статус APT недоступен' "$OUT"
(
    # При тайм-ауте нельзя выдавать частичный результат за актуальную систему.
    # shellcheck disable=SC2329,SC2317 # Подменяет timeout внутри apt_update_count.
    timeout() {
        printf '%s\n' "$*" > "$TEST_AREA/timeout-args"
        return 124
    }
    system_menu_item > "$OUT"
    check_line "$TEST_AREA/timeout-args" '4s apt list --upgradable'
    grep -Fq 'Статус APT недоступен' "$OUT"
)
echo 'unexpected output' > "$TEST_AREA/upgrades"
system_menu_item > "$OUT"
grep -Fq 'Статус APT недоступен' "$OUT"
cat > "$TEST_AREA/upgrades" <<'PACKAGES'
curl/stable 8.0 amd64 [upgradable from: 7.0]
libc6/stable-security 2.40 amd64 [upgradable from: 2.39]
PACKAGES
COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
grep -Fq 'Обновить систему · Доступно: 2' "$OUT"
(
    TERM=xterm-256color set_palette
    COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    grep -Fq "${yellow}Доступно обновлений: 2${reset}" "$OUT"
)
if grep -q '^apt-get ' "$CALLS"; then exit 1; fi
pass 'Статус APT без установки пакетов, устаревшие и пустые списки, ошибки и число обновлений'

touch -d '2 days ago' "$APT_STATE/periodic/update-success-stamp"
TERM=xterm-256color NO_COLOR='' run_action 2 <<< '' > "$OUT" 2>&1
[[ $(grep -Fc 'Выберите режим: ' "$OUT") == 1 ]]
if grep -Eq 'Ваш ответ:|Установить обновления' "$OUT"; then exit 1; fi
check_line "$CALLS" 'apt-get -o APT::Update::Error-Mode=any update'
check_line "$CALLS" 'apt-get -o Dpkg::Progress-Fancy=1 dist-upgrade -y'
check_line "$CALLS" 'apt-get -o Dpkg::Progress-Fancy=1 autoremove -y'
(
    TERM=xterm-256color set_palette
    COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    grep -Fq "${green}Система обновлена${reset}" "$OUT"
)
if grep -q reboot "$CALLS"; then exit 1; fi
TERM=xterm NO_COLOR='' run_action 2 <<< 2 > "$OUT" 2>&1
[[ $(grep -Fc 'Выберите режим: ' "$OUT") == 1 ]]
if grep -Eq 'Ваш ответ:|Установить обновления' "$OUT"; then exit 1; fi
[[ $(grep -Fc 'Dpkg::Progress-Fancy=1' "$CALLS") == 4 ]]
check_line "$CALLS" 'systemctl reboot'
FAIL_COMMAND='apt-get -o APT::Update::Error-Mode=any update' reject run_action 2 <<< 2
COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
grep -Fq 'Ошибка обновления APT' "$OUT"
[[ $(grep -c 'dist-upgrade' "$CALLS") == 2 ]]
[[ $(grep -c reboot "$CALLS") == 1 ]]
pass 'Обновление, выбор перезагрузки и остановка при ошибке'

TERM=xterm NO_COLOR='' FAIL_COMMAND='apt-get -o Dpkg::Progress-Fancy=1 dist-upgrade -y' reject run_action 2 <<< 2
system_menu_item > "$OUT"
grep -Fq 'Ошибка обновления APT' "$OUT"
if grep -q 'autoremove' "$CALLS"; then exit 1; fi
TERM=xterm NO_COLOR='' FAIL_COMMAND='apt-get -o Dpkg::Progress-Fancy=1 autoremove -y' reject run_action 2 <<< 2
system_menu_item > "$OUT"
grep -Fq 'Ошибка обновления APT' "$OUT"
run_action 2 <<< 1 > "$OUT" 2>&1
system_menu_item > "$OUT"
grep -Fq 'Система обновлена' "$OUT"
if grep -q '^systemctl reboot' "$CALLS"; then exit 1; fi
pass 'Без перезагрузки при ошибке установки, очистки или выборе первого режима'

TERM=xterm NO_COLOR=1 run_action 2 <<< 1 > "$OUT" 2>&1
TERM=dumb NO_COLOR='' run_action 2 <<< 1 > "$OUT" 2>&1
[[ $(grep -Fc 'Dpkg::Progress-Fancy=0' "$CALLS") == 4 ]]
pass 'Вывод без цветной полосы APT при NO_COLOR и TERM=dumb'

if [[ $OSTYPE == linux* && -x /usr/bin/apt ]]; then
    (
        # На новой машине первое чтение индексов может занять больше 4 с.
        # Здесь проверяем формат вывода APT, лимит самого меню проверен выше.
        # shellcheck disable=SC2329,SC2317 # Подменяет timeout внутри apt_update_count.
        timeout() {
            [[ $1 == 4s && $2 == apt ]] || return 1
            shift
            command timeout 30s "$@"
        }
        count=$(PATH=/usr/bin:/bin apt_update_count)
        [[ $count =~ ^[0-9]+$ ]]
    )
    pass 'Чтение списка обновлений через системный apt без изменения пакетов'
fi

printf '#Port 22\nPasswordAuthentication no\nMatch User demo\n    AllowTcpForwarding no\n' > "$SSH_CONFIG"
COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
grep -Eq '3\)  Изменить порт SSH +Текущий порт: 22$' "$OUT"
FAIL_COMMAND="sshd -T -f $SSH_CONFIG" SSH_CONNECTION='a 1234 b 4022' ssh_menu_item > "$OUT"
grep -Fq 'Порт сессии: 4022' "$OUT"
FAIL_COMMAND="sshd -T -f $SSH_CONFIG" ssh_menu_item > "$OUT"
grep -Fq 'Порт не определён' "$OUT"
pass 'Порт SSH в меню, резервный вывод порта сессии и недоступная конфигурация'

cp "$SSH_CONFIG" "$WORK/original-ssh"
default_ssh_rules() {
    printf '%s\n' '22/tcp          ALLOW       Anywhere' \
        '22/tcp (v6)     ALLOW       Anywhere (v6)' > "$TEST_AREA/ufw-22"
}
default_ssh_rules
check_cancel 3
check_cancel 3 q
reject run_action 3 <<< 0
[[ $(tail -n 2 "$OUT") == $'  ❯ Enter — без изменений  0 — отмена\n  Введите новый порт [22]: ' ]]
run_action 3 <<< '' > "$OUT" 2>&1
grep -Fq 'SSH остаётся на порту 22.' "$OUT"
run_action 3 <<< 22 > "$OUT" 2>&1
reject run_action 3 <<< $'-4\n65536\n22abc'
[[ $(grep -Fc 'Нужен номер порта' "$OUT") == 3 ]]
BUSY_PORT=yes reject run_action 3 <<< 2222
grep -Fq 'уже занят' "$OUT"
FAIL_STAGED=yes reject run_action 3 <<< 2222
cmp "$SSH_CONFIG" "$WORK/original-ssh"
if grep -Eq '^(nano |ufw allow|ufw --force delete|systemctl restart)' "$CALLS"; then exit 1; fi
pass 'SSH без изменений при отмене, неверном или занятом порте и ошибке проверки'

FAIL_COMMAND='ufw allow 2222/tcp' reject run_action 3 <<< 2222
cmp "$SSH_CONFIG" "$WORK/original-ssh"
if grep -q '^systemctl restart' "$CALLS"; then exit 1; fi
FAIL_COMMAND='systemctl restart ssh' reject run_action 3 <<< 2222
cmp "$SSH_CONFIG" "$WORK/original-ssh"
if grep -q 'delete allow' "$CALLS"; then exit 1; fi
grep -Fq 'Проверьте SSH вручную' "$OUT"
MISSING_LISTENER=2222 reject run_action 3 <<< 2222
check_line "$CALLS" 'ufw --force delete allow 2222/tcp'
[[ -s $TEST_AREA/ufw-22 ]]
pass 'Сбой UFW и откат файла SSH и нового правила при сбое службы'

UFW_REPLY='Skipping adding existing rule' MISSING_LISTENER=2222 reject run_action 3 <<< 2222
cmp "$SSH_CONFIG" "$WORK/original-ssh"
grep -Fq 'Восстановлен прежний порт SSH 22' "$OUT"
if grep -q 'delete allow' "$CALLS"; then exit 1; fi
pass 'Откат при отсутствии нового слушателя без удаления существующего правила'

run_action 3 <<< 2222 > "$OUT" 2>&1
[[ $(grep -Fc 'Введите новый порт [22]: ' "$OUT") == 1 ]]
if grep -Fq '2 — да' "$OUT" || grep -q '^nano ' "$CALLS"; then exit 1; fi
check_line "$SSH_CONFIG" 'Port 2222'
tail -n +2 "$SSH_CONFIG" | cmp - "$WORK/original-ssh"
check_line "$CALLS" 'ufw allow 2222/tcp'
check_line "$CALLS" 'systemctl restart ssh.socket'
check_line "$CALLS" 'systemctl restart ssh'
check_line "$CALLS" 'ss -H -ltnp sport = :2222'
check_line "$CALLS" 'ufw --force delete allow 22/tcp'
awk '/^systemctl restart ssh$/ {restarted=1}
     /^ss -H -ltnp sport = :2222$/ && restarted {ready=1}
     /^ss -H -ltn sport = :22$/ && ready {checked=1}
     /^ufw --force delete allow 22\/tcp$/ && !checked {exit 1}' "$CALLS"
[[ ! -s $TEST_AREA/ufw-22 ]]
grep -Fq 'Общее разрешение 22/tcp удалено из UFW.' "$OUT"
SSH_CONNECTION='a 1234 b 22' COLUMNS=80 show_menu </dev/null > "$OUT"
grep -Fq 'Текущий порт: 2222' "$OUT"
COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
grep -Fq 'Изменить порт SSH · 2222' "$OUT"
pass 'Смена порта одним вводом, сохранение Match, UFW и ssh.socket'

default_ssh_rules
for failed in 'ss -H -ltn sport = :22' 'ufw --force delete allow 22/tcp'; do
    cp "$WORK/original-ssh" "$SSH_CONFIG"
    FAIL_COMMAND="$failed" run_action 3 <<< 2222 > "$OUT" 2>&1
    check_line "$SSH_CONFIG" 'Port 2222'
    [[ -s $TEST_AREA/ufw-22 ]]
    grep -Eq 'Оставляю правило 22/tcp|Не удалось удалить правило 22/tcp' "$OUT"
done
[[ $(grep -Fxc 'ufw --force delete allow 22/tcp' "$CALLS") == 1 ]]
pass 'Ошибка проверки порта 22 или удаления правила не откатывает рабочий SSH'

printf '  pOrT 2222 # note\nPermitRootLogin no\n' > "$SSH_CONFIG"
FAKE_UFW=inactive FAIL_COMMAND='systemctl is-active --quiet ssh.socket' run_action 3 <<< $'080\n2200' > "$OUT" 2>&1
check_line "$SSH_CONFIG" 'Port 2200'
check_line "$SSH_CONFIG" '# note'
check_line "$SSH_CONFIG" 'PermitRootLogin no'
if grep -Eq '^(ufw allow|ufw --force delete|systemctl restart ssh.socket)' "$CALLS"; then exit 1; fi
check_line "$CALLS" 'systemctl restart ssh'
pass 'Замена существующей директивы, повтор ввода, неактивный UFW и ssh.service'

printf 'Port 22\nPort 2200\n' > "$SSH_CONFIG"
COLUMNS=80 show_menu </dev/null > "$OUT"
grep -Fq 'Порты: 22, 2200' "$OUT"
reject run_action 3 <<< 2222
check_line "$SSH_CONFIG" 'Port 2200'
printf 'Port 22\nListenAddress 127.0.0.1:22\n' > "$SSH_CONFIG"
reject run_action 3 <<< 2222
check_line "$SSH_CONFIG" 'Port 22'
if grep -Eq '^(ufw allow|systemctl restart)' "$CALLS"; then exit 1; fi
pass 'Защита настроек с несколькими портами и фиксированным ListenAddress'

mkdir "$SSH_CONFIG.d"
printf 'Include %s.d/*.conf\n#Port 22\n' "$SSH_CONFIG" > "$SSH_CONFIG"
cp "$SSH_CONFIG" "$WORK/with-include"
printf 'Port 2200\n' > "$SSH_CONFIG.d/10-port.conf"
echo 'PasswordAuthentication no' > "$SSH_CONFIG.d/20-auth.conf"
MISSING_LISTENER=2222 reject run_action 3 <<< 2222
check_line "$SSH_CONFIG.d/10-port.conf" 'Port 2200'
run_action 3 <<< 2222 > "$OUT" 2>&1
cmp "$WORK/with-include" "$SSH_CONFIG"
check_line "$SSH_CONFIG.d/10-port.conf" 'Port 2222'
check_line "$SSH_CONFIG.d/20-auth.conf" 'PasswordAuthentication no'
echo 'Port 2222' > "$SSH_CONFIG.d/30-second.conf"
reject run_action 3 <<< 3333
check_line "$SSH_CONFIG.d/10-port.conf" 'Port 2222'
[[ -s $TEST_AREA/ufw-22 ]]
if grep -Fxq 'ufw --force delete allow 22/tcp' "$CALLS"; then exit 1; fi
pass 'Смена порта и откат в sshd_config.d, защита от конфликтов Include'

# На Linux проверяем синтаксис и итоговые параметры настоящим OpenSSH.
# Конфигурация и ключ временные. Сетевой службе не передаём команд запуска.
if [[ $OSTYPE == linux* && -x /usr/sbin/sshd ]] && has ssh-keygen; then
    (
        sshd() { /usr/sbin/sshd "$@"; }
        config="$TEST_AREA/openssh"
        mkdir "$config.d"
        ssh-keygen -q -t ed25519 -N '' -C test -f "$TEST_AREA/host-key"
        printf 'HostKey %s/host-key\nInclude %s.d/*.conf\n#Port 22\nMatch User demo\n    AllowTcpForwarding no\n' \
            "$TEST_AREA" "$config" > "$config"
        sshd -t -f "$config"
        SSH_CONFIG="$config" stage_ssh_port 2222 "$WORK/main-test" > "$OUT"
        verify_ssh_port "$WORK/main-test" 2222
        printf 'Port 2222\n' > "$config.d/port.conf"
        SSH_CONFIG="$config" stage_ssh_port 2200 "$WORK/include-test" > "$OUT"
        verify_ssh_port "$WORK/include-test" 2200
        [[ $(ssh_ports "$config") == 2222 ]]
    )
    pass 'Проверка подготовленных файлов настоящим sshd без запуска службы'
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        echo '::notice::OpenSSH проверил смену порта в sshd_config и sshd_config.d через sshd -t и -T.'
    fi
fi

(
    COLUMNS=80 LINES=24 FAKE_UFW=inactive show_menu </dev/null > "$OUT"
    grep -Eq '4\)  Настроить и включить UFW +UFW выключен$' "$OUT"
    COLUMNS=80 LINES=24 FAKE_UFW=$'active\n\nExample rule' show_menu </dev/null > "$OUT"
    grep -Eq '4\)  Настроить и включить UFW +UFW включён$' "$OUT"
    if grep -Fq 'Example rule' "$OUT"; then exit 1; fi
    PATH="$TEST_AREA/missing" ufw_menu_item > "$OUT"
    grep -Fq 'UFW не установлен' "$OUT"
    FAIL_COMMAND='ufw status' ufw_menu_item > "$OUT" 2>&1
    grep -Fq 'Статус UFW недоступен' "$OUT"
    FAKE_UFW='active-unknown' ufw_menu_item > "$OUT" 2>&1
    [[ $(wc -l < "$OUT") == 1 ]]
    grep -Fq 'Статус UFW недоступен' "$OUT"
    COLUMNS=40 LINES=20 FAKE_UFW=inactive show_menu </dev/null > "$OUT"
    grep -Fq 'Включить UFW · выкл.' "$OUT"
    [[ $(wc -L < "$OUT") -lt 40 ]]
    TERM=xterm-256color set_palette
    FAKE_UFW=active ufw_menu_item > "$OUT"
    grep -Fq "${green}· вкл.${reset}" "$OUT"
    FAKE_UFW=inactive ufw_menu_item > "$OUT"
    grep -Fq "${red}· выкл.${reset}" "$OUT"
)
if grep '^ufw ' "$CALLS" | grep -vx 'ufw status'; then exit 1; fi
pass 'Статус UFW в меню, смена состояния, отсутствие команды и ошибки проверки без изменения правил'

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
[[ ! -e $STATE_DIR/remnanode-port ]]
default_ssh_rules
SSH_CONNECTION='192.0.2.1 40000 192.0.2.2 22' run_action 4 \
    <<< $'\n-1\n443\n2222\n3000\n0.0.0.0/0\n192.0.2.45' > "$OUT" 2>&1
if grep -Fq 'Ваш ответ:' "$OUT"; then exit 1; fi
grep '^ufw ' "$CALLS" > "$WORK/actual"
cat > "$WORK/expected" <<'RULES'
ufw allow 2222/tcp
ufw allow 443/tcp
ufw allow from 192.0.2.45 proto tcp to any port 3000
ufw allow 80/tcp
ufw deny out 25/tcp
ufw deny out 465/tcp
ufw deny out 587/tcp
ufw --force enable
ufw status
ufw --force delete allow 22/tcp
ufw status
ufw status numbered
RULES
diff -u "$WORK/expected" "$WORK/actual"
[[ ! -s $TEST_AREA/ufw-22 ]]
[[ $(<"$STATE_DIR/remnanode-port") == 3000 ]]
FAIL_COMMAND='ufw allow 2222/tcp' reject run_action 4 <<< $'\n3000\n192.0.2.45'
[[ $(grep -c 'ufw --force enable' "$CALLS") == 1 ]]
pass 'Валидация портов, правила UFW, порядок включения и защита SSH'

default_ssh_rules
check_cancel 4 $'\n5554\n0'
FAIL_COMMAND='ufw --force enable' reject run_action 4 <<< $'\n5554\n192.0.2.1'
[[ $(saved_node_port) == 3000 && -s $TEST_AREA/ufw-22 ]]
run_action 4 <<< $'\n5554\n192.0.2.1' > "$OUT" 2>&1
[[ $(<"$STATE_DIR/remnanode-port") == 5554 && ! -s $TEST_AREA/ufw-22 ]]
COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
grep -Eq '7\)  Установить RemnaNode +Нет конфига · Порт из UFW: 5554$' "$OUT"
COLUMNS=40 LINES=20 show_menu </dev/null > "$OUT"
grep -Fq 'Установить RemnaNode · 5554' "$OUT"
[[ $(wc -L < "$OUT") -lt 40 ]]
screen_cols=80
pass 'Порт ноды сохраняется только после успешного включения UFW и виден рядом с пунктом 7'

(
    export SSH_CONNECTION='192.0.2.1 40000 192.0.2.2 22'
    input=$'\n5554\n192.0.2.1'
    default_ssh_rules
    BUSY_PORT=yes run_action 4 <<< "$input" > "$OUT" 2>&1
    grep -Fq 'Порт 22 всё ещё принимает подключения.' "$OUT"
    if grep -Fxq 'ufw allow 22/tcp' "$CALLS"; then exit 1; fi
    MISSING_LISTENER=2222 run_action 4 <<< "$input" > "$OUT" 2>&1
    run_action 4 <<< "2200$input" > "$OUT" 2>&1
    [[ $(grep -Fxc 'ufw allow 22/tcp' "$CALLS") == 2 && -s $TEST_AREA/ufw-22 ]]
    : > "$TEST_AREA/ufw-22"
    run_action 4 <<< "$input" > "$OUT" 2>&1
    BUSY_PORT=yes run_action 4 <<< "$input" > "$OUT" 2>&1
    [[ $(grep -Fxc 'ufw allow 22/tcp' "$CALLS") == 2 ]]
    if grep -Fq 'delete allow' "$CALLS"; then exit 1; fi
)
pass 'UFW сохраняет 22 при занятом порте или неподтверждённом переносе и не открывает его повторно после переноса'

FAKE_UFW=$'active\n22/tcp ALLOW IN 192.0.2.1\n22/tcp DENY Anywhere\nOpenSSH ALLOW Anywhere\n2222/tcp ALLOW Anywhere' \
    remove_default_ssh_rule 2222 > "$OUT" 2>&1
FAKE_UFW=$'active\n22/tcp ALLOW Anywhere\n22/tcp (v6) ALLOW Anywhere (v6) # custom' \
    remove_default_ssh_rule 2222 > "$OUT" 2>&1
if grep -Fq 'delete allow' "$CALLS"; then exit 1; fi
pass 'Правила с адресом, профилем, комментарием и запреты не удаляются'

FAKE_UFW=$'active\n22/tcp (v6) ALLOW IN Anywhere (v6)' remove_default_ssh_rule 2222 > "$OUT" 2>&1
check_line "$CALLS" 'ufw --force delete allow 22/tcp'
grep -Fq 'Не удалось подтвердить удаление правила 22/tcp' "$OUT"
pass 'Оставшееся разрешение IPv6 после успешного ответа UFW вызывает предупреждение'

check_legacy_port() {
    local STATE_DIR="$TEST_AREA/legacy-state" SSH_CONFIG="$TEST_AREA/legacy-sshd"
    local rules=$'active\n77/tcp ALLOW 192.0.2.1\n80/tcp ALLOW Anywhere\n443/tcp ALLOW 192.0.2.1\n25/tcp DENY OUT Anywhere\n5554/tcp ALLOW 192.0.2.1'
    echo 'Port 77' > "$SSH_CONFIG"
    FAKE_UFW="$rules" show_node_port > "$OUT" 2>&1
    grep -Fq 'Возможный порт RemnaNode по правилам UFW: 5554/TCP' "$OUT"
    if grep -Fq '192.0.2.1' "$OUT"; then exit 1; fi
    FAKE_UFW="$rules"$'\n8080/tcp ALLOW IN 192.0.2.2' reject possible_node_port
    FAKE_UFW=inactive reject possible_node_port
    FAIL_COMMAND='ufw status' reject possible_node_port
    [[ ! -e $STATE_DIR ]]
    mkdir "$STATE_DIR"
    printf '5554\nbad\n' > "$STATE_DIR/remnanode-port"
    reject saved_node_port
    FAKE_UFW=inactive show_node_port > "$OUT" 2>&1
    grep -Fq 'Порт RemnaNode неизвестен' "$OUT"
}
check_legacy_port
pass 'Старые правила UFW, неизвестный порт, несколько вариантов и повреждённый файл'

run_action 6 <<< 2 > "$OUT" 2>&1
grep -Fq 'Посмотреть задачи в cron' "$OUT"
grep -Fq 'У root пока нет задач в cron.' "$OUT"
[[ ! -e $TEST_AREA/installed-cron ]]
printf '%s\n' '# Comment' 'SHELL=/bin/bash' '@reboot /usr/bin/backup' > "$TEST_AREA/installed-cron"
cp "$TEST_AREA/installed-cron" "$WORK/original-cron"
run_action 6 <<< 2 > "$OUT" 2>&1
check_line "$OUT" '@reboot /usr/bin/backup'
if grep -Eq 'SHELL=|# Comment' "$OUT"; then exit 1; fi
FAIL_COMMAND='crontab -l' reject run_action 6 <<< 2
grep -Fq 'Не удалось прочитать расписание root.' "$OUT"
cmp "$TEST_AREA/installed-cron" "$WORK/original-cron"
if grep -Fvx 'crontab -l' "$CALLS"; then exit 1; fi
pass 'Просмотр расписания root без записи, перезапуска cron или установки пакетов'

run_action 6 <<< 3 > "$OUT" 2>&1
[[ $(grep -Fc '0 — отмена' "$OUT") == 1 ]]
echo '0 3 * * 3 /usr/bin/backup' >> "$TEST_AREA/installed-cron"
echo '0 4 * * * /sbin/reboot' >> "$TEST_AREA/installed-cron"
run_action 6 <<< 3 > "$OUT" 2>&1
run_action 6 <<< 3 > "$OUT" 2>&1
[[ $(grep -c 'apt-get upgrade' "$TEST_AREA/installed-cron") == 1 ]]
[[ $(grep -c '/sbin/reboot' "$TEST_AREA/installed-cron") == 1 ]]
check_line "$TEST_AREA/installed-cron" '15 3 * * 2 /sbin/reboot'
run_action 6 <<< 2 > "$OUT" 2>&1
check_line "$OUT" '15 3 * * 2 /sbin/reboot'
run_action 6 <<< 1 > "$OUT" 2>&1
check_line "$TEST_AREA/installed-cron" '0 3 * * 3 /usr/bin/backup'
if grep -q '/sbin/reboot' "$TEST_AREA/installed-cron"; then exit 1; fi
check_line "$TEST_AREA/installed-cron" '@reboot /usr/bin/backup'
FAIL_COMMAND='crontab -l' reject run_action 6 <<< 1
check_line "$TEST_AREA/installed-cron" '0 3 * * 3 /usr/bin/backup'
pass 'Пустой crontab, повтор, отключение ребута, чужие задания и ошибка чтения'

run_action 7 </dev/null > "$OUT" 2>&1
grep -Fq 'Порт RemnaNode для панели Remnawave (пункт 4): 5554/TCP' "$OUT"
if grep -Fq '0 — отмена' "$OUT"; then exit 1; fi
check_line "$CALLS" 'docker compose config -q'
check_line "$CALLS" 'docker compose up -d'
check_line "$CALLS" 'docker compose logs -f -t'
pass 'Установка RemnaNode с существующим Docker'
run_action 7 </dev/null > "$OUT" 2>&1
grep -Fq 'Порт RemnaNode для панели Remnawave (пункт 4): 5554/TCP' "$OUT"
check_line "$CALLS" 'nano docker-compose.yml'
grep -Fq 'Резервная копия' "$OUT"
pass 'Повторная установка ноды открывает редактор сразу после резервной копии'

(
    NODE_DIR="$TEST_AREA/existing-node"
    mkdir "$NODE_DIR"
    for file in docker-compose.yaml docker-compose.yml compose.yml compose.yaml; do
        echo 'services: {}' > "$NODE_DIR/$file"
        export EXPECT_COMPOSE_FILE="$file"
        run_action 7 </dev/null > "$OUT" 2>&1
        check_line "$CALLS" "nano $file"
        run_action 5 <<< 1 > "$OUT" 2>&1
        if [[ $file == docker-compose.yaml && -e $NODE_DIR/docker-compose.yml ]]; then exit 1; fi
    done
)
pass 'Установка и перезапуск RemnaNode используют один и тот же файл Compose'

(
    # Имитируем чистую систему, сохраняя заглушки в PATH.
    has() {
        case "$1" in
            curl) grep -Fxq 'apt-get install -y curl' "$CALLS" ;;
            docker) grep -Fxq 'mock installer' "$CALLS" ;;
            *) command -v "$1" >/dev/null 2>&1 ;;
        esac
    }
    if has curl || has docker; then exit 1; fi
    NODE_DIR="$TEST_AREA/new-node"
    run_action 7 </dev/null > "$OUT" 2>&1
    if grep -Fq 'Ваш ответ:' "$OUT"; then exit 1; fi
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

check_cancel 8
check_cancel 8 ''
[[ ! -e $ROTATE_CONFIG && ! -d $LOG_ROOT ]]
mkdir -p "$LOG_ROOT/remnanode" "$LOG_ROOT/subdir"
echo demo > "$LOG_ROOT/remnanode/demo.log.gz"
echo active > "$LOG_ROOT/remnanode/demo.log"
echo keep > "$LOG_ROOT/remnanode/unrelated.gz"
echo demo > "$LOG_ROOT/service.log"
echo demo > "$LOG_ROOT/subdir/other.log"
echo binary > "$LOG_ROOT/wtmp"
echo binary > "$LOG_ROOT/system.journal"
check_cancel 8 $'1\n1'
check_line "$ROTATE_CONFIG" '    size 50M'
check_line "$ROTATE_CONFIG" '    rotate 5'
screen_cols=40 rotation_menu_item > "$OUT"
grep -Fq 'Ротация логов · готово' "$OUT"
rotation_menu_item > "$OUT"
grep -Fq 'Настроена · 50 МБ × 5' "$OUT"
check_cancel 8 $'1\n'
grep -Fq 'Варианты 2 и 3 сразу очищают выбранные логи.' "$OUT"
[[ -s $LOG_ROOT/remnanode/demo.log.gz && -s $LOG_ROOT/remnanode/demo.log && -s $LOG_ROOT/service.log ]]
if grep -Fq 'logrotate -f ' "$CALLS"; then exit 1; fi
pass 'Установка и повторная настройка logrotate без принудительной ротации и удаления'

FAIL_COMMAND="logrotate -f $WORK/remnanode" reject run_action 8 <<< 2
[[ -s $LOG_ROOT/remnanode/demo.log.gz && -s $LOG_ROOT/remnanode/demo.log ]]
run_action 8 <<< $'1\n2' > "$OUT" 2>&1
[[ ! -e $LOG_ROOT/remnanode/demo.log.gz && ! -s $LOG_ROOT/remnanode/demo.log ]]
[[ -s $LOG_ROOT/remnanode/unrelated.gz && -s $LOG_ROOT/service.log ]]
echo fresh > "$LOG_ROOT/remnanode/demo.log"
echo config > "$ROTATE_CONFIG"
rotation_menu_item > "$OUT"
grep -Fq 'Другие правила logrotate' "$OUT"
run_action 8 <<< 2 > "$OUT" 2>&1
[[ ! -e $LOG_ROOT/remnanode/demo.log.1.gz && ! -s $LOG_ROOT/remnanode/demo.log ]]
check_line "$ROTATE_CONFIG" config
run_action 8 <<< 2 > "$OUT" 2>&1
grep -Fq 'для очистки нет' "$OUT"
pass 'Очистка RemnaNode после установки и при повторном входе, в том числе без старых архивов'

echo fresh > "$LOG_ROOT/remnanode/demo.log"
check_cancel 8
[[ -s $LOG_ROOT/service.log && -s $LOG_ROOT/subdir/other.log ]]
if [[ $OSTYPE == linux* ]]; then
    ln -s "$LOG_ROOT/wtmp" "$LOG_ROOT/link.log"
    ln "$LOG_ROOT/system.journal" "$LOG_ROOT/other.log"
fi
run_action 8 <<< 3 > "$OUT" 2>&1
if grep -Eq 'CLEAR|Ваш ответ:' "$OUT"; then exit 1; fi
[[ -f $LOG_ROOT/service.log && ! -s $LOG_ROOT/service.log && ! -s $LOG_ROOT/subdir/other.log ]]
[[ -s $LOG_ROOT/remnanode/demo.log && -s $LOG_ROOT/system.journal && -s $LOG_ROOT/wtmp ]]
check_line "$ROTATE_CONFIG" config
if grep -q '^logrotate ' "$CALLS"; then exit 1; fi
run_action 8 <<< 3 > "$OUT" 2>&1
grep -Fq 'нет логов для очистки' "$OUT"
pass 'Очистка /var/log по выбору 3 без запроса CLEAR с исключением архива, ноды и системных баз'
check_cancel 8 $'1\n0'
grep -Fq 'Резервная копия' "$OUT"
check_line "$ROTATE_CONFIG" '    size 50M'
pass 'Переустановка logrotate делает копию конфигурации и предлагает выбор очистки'

run_action 9 </dev/null > "$OUT" 2>&1
check_line "$OUT" 'Установлено! Запуск: multitest'
[[ -s $BIN_DIR/multitest ]]
cp "$BIN_DIR/multitest" "$WORK/saved"
[[ $(grep -c '^curl ' "$CALLS") == 1 ]]
FAIL_COMMAND=$(grep '^curl ' "$CALLS") reject run_action 9 </dev/null
[[ $(grep -c '^curl ' "$CALLS") == 2 ]]
cmp "$BIN_DIR/multitest" "$WORK/saved"
run_action 9 </dev/null > "$OUT" 2>&1
run_action 10 <<< $'\ny\n1' > "$OUT" 2>&1
check_line "$CALLS" 'mock installer'
grep -Fq 'Введите путь к логу Xray [/var/log/remnanode/access.log]: ' "$OUT"
check_line "$TEST_AREA/log-path" '/var/log/remnanode/access.log'
check_line "$CALLS" 'create y'
check_line "$CALLS" 'firewall 1'
check_line "$CALLS" 'systemctl --no-pager status tblocker'
pass 'Установка multitest и путь tblocker по Enter с отдельными вопросами создания файла и файрвола'

touch "$LOG_ROOT/remnanode/access.log"
run_action 10 <<< $'/var/log/custom xray/access.log\n2' > "$OUT" 2>&1
check_line "$TEST_AREA/log-path" '/var/log/custom xray/access.log'
check_line "$CALLS" 'firewall 2'
if grep -q '^create ' "$CALLS"; then exit 1; fi
printf '%s\n' 'read -r custom_path' > "$WORK/changed-installer"
prepare_tblocker "$WORK/changed-installer" > "$OUT" 2>&1
check_line "$WORK/changed-installer" 'read -r custom_path'
grep -Fq 'введите /var/log/remnanode/access.log вручную' "$OUT"
pass 'Собственный путь для tblocker и сохранение исходного запроса при изменении установщика'

(
    TERM=xterm-256color set_palette
    COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    [[ $(grep -F 'Установить multitest' "$OUT") == *"${green}Установлен${reset}" ]]
    grep -Fq "${green}RemnaNode запущена${reset}" "$OUT"
    grep -Fq "${green}cron запущен${reset}" "$OUT"
    grep -Fq "${green}tblocker запущен${reset}" "$OUT"
    mv "$BIN_DIR/multitest" "$TEST_AREA/removed-multitest"
    FAKE_DOCKER=exited FAKE_SERVICE=missing FAKE_PASSWD=L COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
    [[ $(grep -F 'Установить multitest' "$OUT") == *"${red}Не установлен${reset}" ]]
    grep -Fq "${yellow}Пароль заблокирован${reset}" "$OUT"
    grep -Fq "${red}RemnaNode не запущена${reset}" "$OUT"
    grep -Fq "${red}tblocker не установлен${reset}" "$OUT"
)
FAKE_DOCKER=$'running\nexited' node_menu_item > "$OUT"
grep -Fq 'Контейнеры запущены: 1/2' "$OUT"
FAKE_SERVICE=inactive service_menu_item 6 cron > "$OUT"
grep -Fq 'cron остановлен' "$OUT"
FAIL_COMMAND='systemctl show -p LoadState -p ActiveState tblocker.service' service_menu_item 10 tblocker > "$OUT"
grep -Fq 'Статус tblocker недоступен' "$OUT"
installation_menu_item 9 multitest > "$OUT"
grep -Eq 'Установить multitest +Не установлен' "$OUT"
if grep -Eq '^(curl|apt-get|modprobe|sysctl -q|systemctl enable|systemctl restart) ' "$CALLS"; then exit 1; fi
pass 'Актуальные статусы при удалении multitest, изменении пароля, смене состояния служб и контейнеров'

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
check_icmp_color() (
    TERM=xterm-256color set_palette
    local color=$red
    if [[ $1 == drop ]]; then color=$green; fi
    if [[ $1 == mixed ]]; then color=$yellow; fi
    screen_cols=80 icmp_menu_item active > "$OUT"
    grep -Fq "$color$2${reset}" "$OUT"
    screen_cols=40 icmp_menu_item active > "$OUT"
    grep -Fq "${color}· $3${reset}" "$OUT"
)
check_icmp_color accept 'ICMP разрешён в UFW' 'разрешён'
icmp_menu_item inactive > "$OUT"
grep -Fq 'UFW выключен' "$OUT"
sed 's/time-exceeded -j ACCEPT/time-exceeded -j DROP/' "$WORK/original" > "$UFW_RULES"
check_icmp_color mixed 'ICMP частично заблокирован' 'частично'
cp "$WORK/original" "$UFW_RULES"
cmp "$WORK/original" "$UFW_RULES"
if grep -q '^ufw reload' "$CALLS"; then exit 1; fi
FAKE_UFW=inactive reject run_action 11 </dev/null
FAIL_COMMAND='ufw reload' reject run_action 11 </dev/null
cmp "$WORK/original" "$UFW_RULES"
run_action 11 </dev/null > "$OUT" 2>&1
run_action 11 </dev/null > "$OUT" 2>&1
[[ $(grep -c 'source-quench' "$UFW_RULES") == 1 ]]
[[ $(grep -c 'DROP' "$UFW_RULES") == 3 ]]
check_line "$UFW_RULES" '-A ufw-before-input -p icmp --icmp-type echo-reply -j ACCEPT'
check_icmp_color drop 'ICMP заблокирован в UFW' 'блок.'
echo 'unrecognized' > "$UFW_RULES"
icmp_menu_item active > "$OUT"
grep -Fq 'Статус ICMP недоступен' "$OUT"
reject run_action 11 </dev/null
check_line "$UFW_RULES" 'unrecognized'
pass 'Изменение только двух блоков ICMP, повтор и откат UFW'

bbr_menu_item > "$OUT"
grep -Fq 'Сейчас · cubic + fq_codel' "$OUT"
screen_cols=40 bbr_menu_item > "$OUT"
grep -Fq 'BBR + CAKE · cubic+fq_codel' "$OUT"
FAIL_COMMAND='sysctl -n net.ipv4.tcp_congestion_control net.core.default_qdisc' reject run_action 12 </dev/null
if grep -Eq '^(modprobe|sysctl -q) ' "$CALLS"; then exit 1; fi
FAIL_COMMAND='sysctl -q -w net.core.default_qdisc=cake' reject run_action 12 </dev/null
FAIL_COMMAND='sysctl -q -w net.ipv4.tcp_congestion_control=bbr' reject run_action 12 </dev/null
check_line "$CALLS" 'sysctl -q -w net.core.default_qdisc=fq_codel'
IGNORE_BBR=yes reject run_action 12 </dev/null
[[ $(bbr_defaults) == 'cubic fq_codel' && ! -e $BBR_RULES ]]
mkdir -p "$TEST_AREA/sysctl.d"
echo custom > "$BBR_RULES"
reject run_action 12 </dev/null
check_line "$BBR_RULES" custom
mv "$BBR_RULES" "$TEST_AREA/custom-bbr"
PATH="$TEST_AREA/blocked:$PATH" reject run_action 12 </dev/null
[[ $(bbr_defaults) == 'cubic fq_codel' && ! -e $BBR_RULES ]]
pass 'Неподдерживаемое ядро, откат BBR + CAKE при частичном применении и чужой конфиг'

run_action 12 </dev/null > "$OUT" 2>&1
[[ $(bbr_defaults) == 'bbr cake' ]]
check_line "$CALLS" 'modprobe tcp_bbr'
check_line "$CALLS" 'modprobe sch_cake'
check_line "$BBR_RULES" 'net.ipv4.tcp_congestion_control=bbr'
check_line "$BBR_RULES" 'net.core.default_qdisc=cake'
cp "$BBR_RULES" "$WORK/original-bbr"
run_action 12 </dev/null > "$OUT" 2>&1
grep -Fq 'уже включены' "$OUT"
[[ $(grep -c '^sysctl -q -w ' "$CALLS") == 2 ]]
echo cubic > "$TEST_AREA/cc"
bbr_menu_item > "$OUT"
grep -Fq 'Частично · cubic + cake' "$OUT"
run_action 12 </dev/null > "$OUT" 2>&1
cmp "$BBR_RULES" "$WORK/original-bbr"
bbr_menu_item > "$OUT"
grep -Fq 'BBR и CAKE включены' "$OUT"
pass 'Применение BBR + CAKE, сохранение, повторный запуск и состояние при одном включённом параметре'

check_ipv6_color() (
    local mode
    for mode in xterm xterm-256color; do
        TERM=$mode set_palette
        screen_cols=80 ipv6_menu_item > "$OUT"
        grep -Fq "${!1}IPv6 $2${reset}" "$OUT"
        screen_cols=40 ipv6_menu_item > "$OUT"
        grep -Fq "${!1}· $3${reset}" "$OUT"
    done
)

reject run_action 13 </dev/null
grep -Fq '13  /  Отключить IPv6' "$OUT"
COLUMNS=80 LINES=24 show_menu </dev/null > "$OUT"
grep -Fq 'Статус IPv6 недоступен' "$OUT"
for iface in all default lo eth0; do
    mkdir -p "$IPV6_CONF/$iface"
    echo 0 > "$IPV6_CONF/$iface/disable_ipv6"
done
echo 1 > "$IPV6_CONF/all/disable_ipv6"
[[ $(ipv6_state) == enabled ]]
check_ipv6_color red 'включён' 'вкл.'
echo 1 > "$IPV6_CONF/lo/disable_ipv6"
[[ $(ipv6_state) == partial ]]
check_ipv6_color yellow 'включён частично' 'частично'
ipv6_menu_item > "$OUT"
grep -Fq 'IPv6 включён частично' "$OUT"
SSH_CONNECTION='2001:db8::1 5555 2001:db8::2 22' reject run_action 13 </dev/null
grep -Fq 'Подключитесь по IPv4' "$OUT"
SSH_CLIENT='2001:db8::1 5555 22' reject run_action 13 </dev/null
[[ ! -e $IPV6_RULES && ! -e $IPV6_UNIT ]]
if grep -Eq '^(sysctl -q |systemctl enable )' "$CALLS"; then exit 1; fi
pass 'Статус IPv6 по интерфейсам и защита SSH по IPv6'

mkdir -p "$TEST_AREA/sysctl.d"
echo custom > "$IPV6_RULES"
reject run_action 13 </dev/null
check_line "$IPV6_RULES" custom
rm -- "$IPV6_RULES"
FAIL_COMMAND='systemctl enable maicontrol-ipv6.service' reject run_action 13 </dev/null
[[ ! -e $IPV6_UNIT && ! -e $IPV6_RULES ]]
IGNORE_IFACE=yes reject run_action 13 </dev/null
[[ ! -e $IPV6_UNIT && ! -e $IPV6_RULES && $(ipv6_state) == partial ]]
check_line "$IPV6_CONF/default/disable_ipv6" 0
check_line "$TEST_AREA/ipv6-unit" disabled
pass 'Сохранение чужой конфигурации и откат IPv6 при сбое systemd или частичном применении'

SSH_CONNECTION='192.0.2.1 5555 192.0.2.2 22' run_action 13 </dev/null > "$OUT" 2>&1
[[ $(ipv6_state) == disabled ]]
check_line "$TEST_AREA/ipv6-unit" enabled
check_line "$IPV6_UNIT" 'After=network-online.target'
check_line "$IPV6_UNIT" 'WantedBy=multi-user.target'
check_line "$IPV6_UNIT" "ExecStart=/sbin/sysctl -q -p $IPV6_RULES"
if [[ $OSTYPE == linux* ]] && has systemd-analyze; then
    systemd-analyze verify "$IPV6_UNIT"
fi
run_action 13 </dev/null > "$OUT" 2>&1
grep -Fq 'IPv6 уже выключен' "$OUT"
[[ $(grep -c '^sysctl -q ' "$CALLS") == 1 ]]
echo 0 > "$IPV6_CONF/eth0/disable_ipv6"
sysctl -q -p "$IPV6_RULES"
[[ $(ipv6_state) == disabled ]]
check_ipv6_color green 'выключен' 'выкл.'
ipv6_menu_item > "$OUT"
grep -Fq 'IPv6 выключен' "$OUT"
pass 'Отключение IPv6 по IPv4, автозагрузка, повторный запуск и применение сохранённых параметров'

menu_loop <<< $'1\n\n2\n1\n\n42\n\n0' > "$OUT" 2>&1
if grep -Fq 'Ваш ответ: ' "$OUT"; then exit 1; fi
[[ $(grep -Fc 'Вернуться в меню — Enter: ' "$OUT") == 3 ]]
[[ $(grep -Fc 'Выберите пункт [0–15, A]: ' "$OUT") == 4 ]]
grep -Fq '1  /  Сменить пароль root' "$OUT"
grep -Fq '2  /  Обновить систему' "$OUT"
grep -Fq 'Обновляю списки пакетов...' "$OUT"
[[ $(grep -c '^chpasswd ' "$CALLS") == 1 ]]
pass 'Заголовок выбранного действия, возврат после успеха и ошибки, выход'
