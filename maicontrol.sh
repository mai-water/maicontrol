#!/bin/bash
# maicontrol — интерактивное управление сервером и RemnaNode.
set +x
set -o pipefail

VERSION=1.8.4
# Код отмены доходит до меню и из подоболочек, в том числе через $(read_port ...).
CANCELLED=200
BIN_DIR=/usr/local/bin
BACKUP_DIR=/var/backups/maicontrol
STATE_DIR=/var/lib/maicontrol
AUTO_DIR=/etc/systemd/system
AUTO_UNIT=maicontrol-update
APT_STATE=/var/lib/apt
SSH_CONFIG=/etc/ssh/sshd_config
UFW_RULES=/etc/ufw/before.rules
BBR_RULES=/etc/sysctl.d/99-zz-maicontrol-bbr-cake.conf
IPV6_CONF=/proc/sys/net/ipv6/conf
IPV6_RULES=/etc/sysctl.d/99-zz-maicontrol-ipv6.conf
IPV6_UNIT=/etc/systemd/system/maicontrol-ipv6.service
NODE_DIR=/opt/remnanode
LOG_ROOT=/var/log
ROTATE_CONFIG=/etc/logrotate.d/remnanode
MAICONTROL_URL=https://raw.githubusercontent.com/mai-water/maicontrol/main/maicontrol.sh
MULTITEST_URL=https://raw.githubusercontent.com/saveksme/multitest/master/multitest.sh
TBLOCKER_URL=https://git.new/install
DOCKER_URL=https://get.docker.com/

accent='' green='' yellow='' red='' violet='' dim='' bold='' reset=''
set_palette() {
    bold=$'\e[1m' reset=$'\e[0m'
    case "${TERM:-}" in
        *256color*|*direct*)
            accent=$'\e[38;5;81m' green=$'\e[38;5;86m' yellow=$'\e[38;5;221m'
            violet=$'\e[38;5;141m' red=$'\e[38;5;203m' dim=$'\e[38;5;103m' ;;
        *)
            accent=$'\e[96m' green=$'\e[92m' yellow=$'\e[93m'
            violet=$'\e[95m' red=$'\e[91m' dim=$'\e[90m' ;;
    esac
}
if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-} != dumb ]]; then set_palette; fi

# Прогресс и вопросы идут в stderr, чтобы не попасть в результат $(...).
step() { printf '  %s›  %s%s\n' "$accent" "$*" "$reset" >&2; }
ok()   { printf '%s%s%s%s\n' "$green" "${green:+  ✓  }" "$*" "$reset"; }
warn() { printf '  %s!  %s%s\n' "$yellow" "$*" "$reset" >&2; }
fail() { printf '  %s×  %s%s\n' "$red" "$*" "$reset" >&2; return 1; }
has()  { command -v "$1" >/dev/null 2>&1; }

# Во всех полях курсор стоит сразу после двоеточия и пробела.
read_input() {
    printf '  %s: ' "$2" >&2
    IFS= read -r "$1"
}

ask_field() {
    read_input "$1" "$2" || return "$CANCELLED"
    case "${!1}" in
        0|q|Q) return "$CANCELLED" ;;
    esac
}

field_hint() {
    printf '  %s❯%s ' "$green" "$reset" >&2
    if [[ -n ${1:-} ]]; then printf '%s%s%s  ' "$accent" "$1" "$reset" >&2; fi
    printf '%s0 — отмена%s\n' "$violet" "$reset" >&2
}

return_prompt() {
    printf '\n' >&2
    read_input _ "${green}❯  ${bold}${accent}Вернуться в меню — Enter${reset}"
}

ensure_command() {
    local package=${2:-$1}
    has "$1" && return 0
    warn "Команда $1 не найдена."
    step "Начинаю установку пакета $package..."
    if ! apt-get update -qq || ! apt-get install -y "$package" || ! has "$1"; then
        fail "Не удалось установить $package. Проверьте вывод APT."
        return 1
    fi
    ok "Пакет $package установлен."
}

# Копии хранятся вне каталогов, которые службы читают как конфигурацию.
backup_file() {
    local copy
    (umask 077 && mkdir -p -- "$BACKUP_DIR") || return 1
    copy=$(mktemp "$BACKUP_DIR/${1##*/}.$(date +%Y%m%d-%H%M%S).XXXXXX") || return 1
    cp -p -- "$1" "$copy" || return 1
    step "Резервная копия: $copy"
    printf '%s\n' "$copy"
}

download_script() {
    ensure_command curl || return 1
    step 'Скачиваю скрипт и проверяю синтаксис...'
    curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 \
        --retry 2 -o "$2" "$1" && [[ -s $2 ]] && bash -n "$2"
}

replace_command() {
    local src=$1 name=$2 stage
    [[ -s $src && -f $src ]] && bash -n "$src" || return 1
    mkdir -p "$BIN_DIR" || return 1
    stage=$(mktemp "$BIN_DIR/.$name.XXXXXXXX") || return 1
    if ! install -m 0755 "$src" "$stage" || ! mv -fT -- "$stage" "$BIN_DIR/$name"; then
        rm -f -- "$stage"
        return 1
    fi
}

install_command() {
    step "Проверяю файл и устанавливаю $2..."
    if ! replace_command "$1" "$2"; then
        fail "Не удалось установить $2. Проверьте скачанный файл и права на запись в $BIN_DIR."
        return 1
    fi
    ok "Установлено! Запуск: $2"
}

# Читаем номер как текст, не запускаем скачанный файл для проверки версии.
script_version() {
    local version
    version=$(sed -n 's/^VERSION=//p' "$1") || return 1
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    printf '%s\n' "$version"
}

last_update_check=''
update_maicontrol() {
    local mode=$1 target="$BIN_DIR/maicontrol" candidate="$WORK/maicontrol.sh"
    local installed='' current latest newest
    last_update_check=error
    if [[ -e $target ]] && ! installed=$(script_version "$target"); then
        fail 'Не удалось определить установленную версию. Повторите установку по инструкции в README.'
        return 1
    fi
    current=${installed:-$VERSION}
    step "Проверяю обновления maicontrol на GitHub. Текущая версия — v$current."
    if ! download_script "$MAICONTROL_URL" "$candidate"; then
        fail 'Не удалось скачать или проверить maicontrol. Текущая версия сохранена.'
        return 1
    fi
    if ! latest=$(script_version "$candidate") ||
       [[ $(head -n 1 "$candidate") != '#!/bin/bash' ]] ||
       ! grep -Fxq 'main() {' "$candidate" || [[ $(tail -n 1 "$candidate") != '# maicontrol EOF' ]]; then
        fail 'Получен некорректный файл maicontrol. Текущая версия сохранена.'
        return 1
    fi
    if [[ $current == "$latest" ]]; then
        # Таймер мог заменить команду, пока это меню было открыто.
        if [[ $mode == menu && $current != "$VERSION" ]]; then
            if ! cmp -s "$target" "$candidate"; then
                fail 'Установленный файл отличается от версии на GitHub. Проверьте его перед запуском.'
                return 1
            fi
            menu_next='reload'
            ok "Версия v$current уже установлена. При возврате откроется обновлённое меню."
            return 0
        fi
        last_update_check=current
        ok "У вас последняя версия maicontrol v$current."
        return 0
    fi
    newest=$(printf '%s\n' "$current" "$latest" | LC_ALL=C sort -V | tail -n 1) || return 1
    if [[ $newest != "$latest" ]]; then
        last_update_check=newer
        warn "На GitHub версия v$latest. Оставляю более новую локальную версию v$current."
        return 0
    fi
    last_update_check=$latest
    ok "Доступно обновление maicontrol v$current → v$latest."
    # За время загрузки команду могли обновить или удалить в другой сессии.
    if [[ -e $target ]]; then
        if [[ $(script_version "$target") != "$installed" ]]; then
            fail 'Установленная версия изменилась. Повторите проверку.'
            return 1
        fi
    elif [[ -n $installed ]]; then
        fail 'Команда maicontrol удалена во время проверки. Установка отменена.'
        return 1
    fi
    step "Устанавливаю maicontrol v$latest..."
    if ! replace_command "$candidate" maicontrol; then
        fail 'Не удалось заменить maicontrol. Текущая версия сохранена.'
        return 1
    fi
    ok "maicontrol обновлён до v$latest."
    if [[ $mode == menu ]]; then menu_next='reload'; fi
}

# Обновление по таймеру использует тот же код проверки и замены, что и ручное.
auto_unit_text() {
    case "$1" in
        service) cat <<UNIT
# Managed by maicontrol
[Unit]
Description=Update maicontrol
Wants=network-online.target
After=network-online.target
ConditionFileIsExecutable=$BIN_DIR/maicontrol

[Service]
Type=oneshot
ExecStart=$BIN_DIR/maicontrol update
TimeoutStartSec=5min
UNIT
            ;;
        timer) cat <<'UNIT'
# Managed by maicontrol
[Unit]
Description=Daily maicontrol update

[Timer]
OnCalendar=daily
RandomizedDelaySec=30min
Persistent=true

[Install]
WantedBy=timers.target
UNIT
            ;;
    esac
}

auto_update_state() {
    local kind file count=0 state
    for kind in service timer; do
        file="$AUTO_DIR/$AUTO_UNIT.$kind"
        if [[ ! -e $file && ! -L $file ]]; then continue; fi
        if [[ ! -f $file || -L $file ]] || ! auto_unit_text "$kind" | cmp -s - "$file"; then
            echo conflict
            return
        fi
        (( ++count ))
    done
    if (( count == 0 )); then echo off; return; fi
    if (( count != 2 )); then echo partial; return; fi
    if ! state=$(timeout 2s systemctl show -p UnitFileState -p ActiveState "$AUTO_UNIT.timer" 2>/dev/null); then
        echo unknown
    elif [[ $state == *UnitFileState=enabled* && $state == *ActiveState=active* ]]; then
        echo on
    elif [[ $state == *UnitFileState=disabled* && $state == *ActiveState=inactive* ]]; then
        echo disabled
    else
        echo partial
    fi
}

disable_auto_update() {
    local timer="$AUTO_DIR/$AUTO_UNIT.timer" service="$AUTO_DIR/$AUTO_UNIT.service"
    case "$(auto_update_state)" in
        off) return 0 ;;
        conflict) fail "Файлы $AUTO_UNIT изменены вручную. Проверьте их в $AUTO_DIR."; return 1 ;;
    esac
    step 'Отключаю ежедневное обновление maicontrol...'
    if [[ -f $timer ]]; then systemctl disable --now "$AUTO_UNIT.timer" || return 1; fi
    # Удаление команды не должно пересекаться с её фоновой заменой.
    if [[ -f $service ]]; then systemctl stop "$AUTO_UNIT.service" || return 1; fi
    rm -f -- "$timer" "$service" && systemctl daemon-reload || return 1
    ok 'Автообновление maicontrol выключено.'
}

toggle_auto_update() (
    local state kind file added_timer=no added_service=no enabling=no
    state=$(auto_update_state)
    case "$state" in
        on|partial) disable_auto_update; return $? ;;
        conflict) fail "В $AUTO_DIR уже есть другие файлы $AUTO_UNIT. Изменений нет."; return 1 ;;
        unknown) fail 'Не удалось проверить таймер systemd. Изменений нет.'; return 1 ;;
    esac
    if [[ ! -f $BIN_DIR/maicontrol || ! -x $BIN_DIR/maicontrol ]]; then
        fail 'Сначала установите maicontrol командой bash maicontrol.sh --install.'
        return 1
    fi
    step 'Настраиваю ежедневное обновление maicontrol из ветки main...'
    # shellcheck disable=SC2329,SC2317 # Откат только созданных при этом включении файлов.
    rollback_timer() {
        warn 'Не удалось включить автообновление. Отменяю изменения...'
        if [[ $enabling == yes ]]; then
            systemctl disable --now "$AUTO_UNIT.timer" || warn "Проверьте $AUTO_UNIT.timer."
        fi
        if [[ $added_timer == yes ]]; then rm -f -- "$AUTO_DIR/$AUTO_UNIT.timer"; fi
        if [[ $added_service == yes ]]; then rm -f -- "$AUTO_DIR/$AUTO_UNIT.service"; fi
        systemctl daemon-reload || warn 'Проверьте systemd.'
    }
    trap rollback_timer EXIT
    for kind in service timer; do
        file="$AUTO_DIR/$AUTO_UNIT.$kind"
        if [[ -e $file ]]; then continue; fi
        auto_unit_text "$kind" > "$WORK/$AUTO_UNIT.$kind" || return 1
        install -D -m 0644 "$WORK/$AUTO_UNIT.$kind" "$file" || return 1
        if [[ $kind == timer ]]; then added_timer=yes; else added_service=yes; fi
    done
    systemctl daemon-reload || return 1
    enabling=yes
    systemctl enable --now "$AUTO_UNIT.timer" || return 1
    [[ $(auto_update_state) == on ]] || return 1
    trap - EXIT
    ok 'Автообновление включено. Проверка раз в сутки, даже при закрытом меню.'
)

uninstall_command() {
    local target="$BIN_DIR/maicontrol"
    disable_auto_update || return 1
    if [[ ! -e $target && ! -L $target ]]; then
        printf 'maicontrol уже удалён.\n'
        return 0
    fi
    rm -- "$target" || return 1
    ok 'maicontrol удалён. Настройки сервера сохранены.'
}

uninstall_from_menu() {
    step "Удаляю $BIN_DIR/maicontrol и его таймер автообновления."
    step 'Настройки сервера, нода и резервные копии останутся на месте.'
    uninstall_command || return 1
    menu_next='exit'
}

change_password() {
    local password
    step 'Проверяю OpenSSL и chpasswd...'
    ensure_command openssl && ensure_command chpasswd passwd || return 1
    step 'Генерирую новый пароль и меняю его для root...'
    # Отдельный Bash с errexit и pipefail прервёт команду при ошибке генератора.
    password=$(bash -eo pipefail <<'PASSWORD'
PASS=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c16); echo "root:$PASS" | chpasswd && echo "$PASS"
PASSWORD
    ) || return 1
    ok 'Пароль успешно изменен!'
    printf '\n  %s┃  %sНовый пароль:%s %s%s%s\n' "$violet" "$accent" "$reset" "$bold" "$password" "$reset"
    unset password
}

apt_refresh_time=0
update_system() {
    local mode progress=1
    # Полоса dpkg использует цвет и перемещение курсора в терминале.
    if [[ -n ${NO_COLOR:-} || ${TERM:-} == dumb ]]; then progress=0; fi
    menu_item 1 'Обновить без перезагрузки'
    menu_item 2 'Обновить и сразу перезагрузить сервер'
    field_hint 'Enter — без перезагрузки'
    while :; do
        ask_field mode 'Выберите режим' || return $?
        case "$mode" in
            1|2|'') break ;;
            *) warn 'Введите 1, 2 или 0.' ;;
        esac
    done
    apt_refresh_time=-1
    step 'Обновляю списки пакетов...'
    if ! apt-get -o APT::Update::Error-Mode=any update; then
        fail 'Не удалось обновить списки APT. Установка пакетов отменена.'
        return 1
    fi
    step 'Устанавливаю обновления системы...'
    apt-get -o "Dpkg::Progress-Fancy=$progress" dist-upgrade -y || return 1
    step 'Удаляю ненужные зависимости...'
    apt-get -o "Dpkg::Progress-Fancy=$progress" autoremove -y || return 1
    apt_refresh_time=${EPOCHSECONDS:-$(date +%s)}
    ok 'Обновление системы завершено.'
    if [[ $mode == 2 ]]; then
        step 'Перезагружаю сервер...'
        systemctl reboot
    fi
}

valid_port() {
    [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$1 <= 65535 ))
}

valid_panel_ipv4() {
    local octet
    local -a octets
    [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS=. read -r -a octets <<< "$1"
    for octet in "${octets[@]}"; do
        [[ $octet == 0 || $octet != 0* ]] && (( 10#$octet <= 255 )) || return 1
    done
    (( octets[0] > 0 && octets[0] != 127 && octets[0] < 224 ))
}

read_port() {
    local title=$1 fallback=$2 port suffix=''
    [[ -z $fallback ]] || suffix=" [$fallback]"
    while :; do
        ask_field port "$title$suffix" || return $?
        port=${port:-$fallback}
        if valid_port "$port"; then
            printf '%s\n' "$port"
            return 0
        fi
        warn 'Нужен номер порта от 1 до 65535 без ведущих нулей.'
    done
}

ssh_ports() {
    # -T учитывает Include и порт по умолчанию, даже если Port закомментирован.
    sshd -T -f "$1" | awk '$1 == "port" && !seen[$2]++ {print $2}'
}

ufw_state() {
    local status
    status=$(LC_ALL=C ufw status) || return 1
    case "${status%%$'\n'*}" in
        'Status: active')   echo active ;;
        'Status: inactive') echo inactive ;;
        *) fail 'Не удалось определить состояние UFW.' ;;
    esac
}

restart_ssh() {
    systemctl daemon-reload || return 1
    if [[ $1 == socket ]]; then
        systemctl restart ssh.socket || return 1
    fi
    systemctl restart ssh
}

check_ssh_listener() {
    local port=$1 mode=$2 listeners
    listeners=$(ss -H -ltnp "sport = :$port") || return 1
    if [[ $listeners == *'"sshd"'* || ( $mode == socket && $listeners == *'"systemd"'* ) ]]; then
        return 0
    fi
    fail "SSH не слушает порт $port. Проверьте ssh.socket и ListenAddress."
}

# Подготавливаем копию для sshd. Если Port задан в стандартном Include,
# меняем только его файл и проверяем весь конфиг с копиями остальных фрагментов.
stage_ssh_port() {
    local port=$1 dir="$SSH_CONFIG.d" shadow="$2.d" file
    local source="$SSH_CONFIG" staged=$2
    local pattern='^[[:space:]]*port([[:space:]]|=)'
    if [[ -d $dir ]] && awk -v glob="$dir/*.conf" '
        tolower($1) == "match" {exit}
        tolower($1) == "include" && $2 == glob {found=1}
        END {exit !found}
    ' "$SSH_CONFIG"; then
        for file in "$dir"/*.conf; do
            [[ -f $file ]] || continue
            if grep -Eiq "$pattern" "$file"; then
                if [[ $source != "$SSH_CONFIG" ]] || grep -Eiq "$pattern" "$SSH_CONFIG"; then
                    fail 'Port задан в нескольких файлах SSH. Настройки сохранены без изменений.'
                    return 1
                fi
                source=$file
            fi
        done
    fi
    if [[ $source != "$SSH_CONFIG" ]]; then
        mkdir -p "$shadow" || return 1
        for file in "$dir"/*.conf; do
            [[ -f $file ]] || continue
            cp -- "$file" "$shadow/" || return 1
        done
        awk -v glob="$dir/*.conf" -v tmp="$shadow/*.conf" '
            tolower($1) == "include" && $2 == glob { $2 = tmp }
            { print }
        ' "$SSH_CONFIG" > "$staged" || return 1
        staged="$shadow/${source##*/}"
    fi
    # Вставляем глобальную директиву до Include и Match. Сохраняем комментарии.
    awk -v port="$port" -v pattern="$pattern" '
        BEGIN {print "Port " port}
        tolower($0) ~ pattern {
            if (match($0, /#.*/)) print substr($0, RSTART)
            next
        }
        {print}
    ' "$source" > "$staged" || return 1
    printf '%s\n' "$source"
}

verify_ssh_port() {
    sshd -t -f "$1" || return 1
    if ! sshd -T -f "$1" | awk -v port="$2" '
        $1 == "port" {seen=1; if ($2 != port) conflict=1}
        $1 == "listenaddress" && $2 !~ (":" port "$") {conflict=1}
        END {exit (!seen || conflict)}
    '; then
        fail "Не удалось задать единственный порт $2. Проверьте Include и ListenAddress."
        return 1
    fi
}

# Старая сессия на 22 может оставаться открытой после переноса SSH.
ssh_on_new_port() {
    local port=$1 mode=service
    [[ $port != 22 ]] || return 1
    verify_ssh_port "$SSH_CONFIG" "$port" >/dev/null 2>&1 || return 1
    if systemctl is-active --quiet ssh.socket; then mode=socket; fi
    check_ssh_listener "$port" "$mode" >/dev/null 2>&1
}

remove_default_ssh_rule() {
    local status listeners
    local rule='^[[:blank:]]*22/tcp([[:blank:]]+\(v6\))?[[:blank:]]+ALLOW([[:blank:]]+IN)?[[:blank:]]+Anywhere([[:blank:]]+\(v6\))?[[:blank:]]*'
    if ! status=$(LC_ALL=C ufw status) || [[ ${status%%$'\n'*} != 'Status: active' ]]; then
        warn 'Не удалось проверить UFW. Проверьте правило 22/tcp вручную.'
        return 0
    fi
    # Удаление по исходному правилу охватывает IPv4 и IPv6. Не трогаем
    # правила с комментарием, ограничением по адресу или интерфейсу.
    if grep -Eq "${rule}#" <<< "$status"; then
        warn 'У правила 22/tcp есть комментарий. Оставляю его без изменений.'
        return 0
    fi
    grep -Eq "${rule}$" <<< "$status" || return 0
    if ! ssh_on_new_port "$1" || ! listeners=$(ss -H -ltn 'sport = :22' 2>/dev/null); then
        warn 'Не удалось проверить порты SSH. Оставляю правило 22/tcp.'
        return 0
    fi
    if [[ -n $listeners ]]; then
        warn 'Порт 22 всё ещё принимает подключения. Оставляю правило 22/tcp.'
        return 0
    fi
    step 'Удаляю общее разрешение 22/tcp в UFW...'
    if ! ufw --force delete allow 22/tcp; then
        warn 'Не удалось удалить правило 22/tcp. Проверьте ufw status numbered.'
    elif ! status=$(LC_ALL=C ufw status) || [[ ${status%%$'\n'*} != 'Status: active' ]] ||
        grep -Eq "${rule}$" <<< "$status"; then
        warn 'Не удалось подтвердить удаление правила 22/tcp. Проверьте ufw status numbered.'
    else
        ok 'Общее разрешение 22/tcp удалено из UFW.'
    fi
}

edit_ssh() {
    local staged original source old port busy state=inactive mode=service
    local ufw_result=''
    step 'Проверяю конфигурацию OpenSSH...'
    if [[ ! -f $SSH_CONFIG ]] || ! has sshd; then
        fail 'Не найден сервер OpenSSH.'
        return 1
    fi
    old=$(ssh_ports "$SSH_CONFIG") || return 1
    if ! valid_port "$old"; then
        fail 'Нужен один действующий порт SSH. Настройки нескольких портов оставлены без изменений.'
        return 1
    fi
    printf '  Текущий порт SSH: %s%s%s\n' "$green" "$old" "$reset"
    warn 'Оставьте эту сессию открытой. Разрешите новый TCP-порт в панели хостинга.'
    if has ufw; then state=$(ufw_state) || return 1; fi
    if [[ $state == active ]]; then
        warn 'UFW включён. Для нового порта будет разрешён вход со всех адресов.'
        if [[ $old == 22 ]]; then
            step 'После успешного переноса SSH уберу общее разрешение 22/tcp, если порт освободится.'
        fi
    fi
    field_hint 'Enter — без изменений'
    port=$(read_port 'Введите новый порт' "$old") || return $?
    if [[ $port == "$old" ]]; then
        ok "SSH остаётся на порту $old. Изменений нет."
        return 0
    fi
    step "Проверяю, свободен ли TCP-порт $port..."
    ensure_command ss iproute2 || return 1
    busy=$(ss -H -ltn "sport = :$port") || return 1
    if [[ -n $busy ]]; then
        fail "Порт $port уже занят. Изменения отменены."
        return 1
    fi
    step "Готовлю конфигурацию SSH для порта $port и проверяю её..."
    staged=$(mktemp "$WORK/sshd_config.XXXXXXXX") || return 1
    source=$(stage_ssh_port "$port" "$staged") || return 1
    verify_ssh_port "$staged" "$port" || return 1
    if [[ $source != "$SSH_CONFIG" ]]; then staged="$staged.d/${source##*/}"; fi
    if systemctl is-active --quiet ssh.socket; then mode=socket; fi
    original=$(backup_file "$source") || return 1
    if [[ $state == active ]]; then
        step "Разрешаю $port/tcp в UFW..."
        ufw_result=$(LC_ALL=C ufw allow "$port/tcp") || return 1
    fi
    step 'Применяю настройки и перезапускаю SSH...'
    if cp -- "$staged" "$source" && verify_ssh_port "$SSH_CONFIG" "$port" &&
        restart_ssh "$mode" && check_ssh_listener "$port" "$mode"; then
        ok "Порт SSH изменён: $old → $port."
        if [[ $state == active && $old == 22 ]]; then remove_default_ssh_rule "$port"; fi
        warn "Проверьте вход на порт $port из второго терминала до закрытия этой сессии."
        return 0
    fi
    warn 'Не удалось применить SSH. Восстанавливаю предыдущий файл.'
    if ! cp -p -- "$original" "$source" || ! sshd -t -f "$SSH_CONFIG" ||
        ! restart_ssh "$mode" || ! check_ssh_listener "$old" "$mode"; then
        warn "Проверьте SSH вручную! Копия: $original"
        if [[ $state == active ]]; then warn "До проверки доступа оставляю правило UFW для $port/tcp."; fi
        return 1
    fi
    ok "Восстановлен прежний порт SSH $old."
    # Не удаляем правило, если оно уже было хотя бы для одного семейства адресов.
    if [[ $ufw_result == 'Rule added' || $ufw_result == $'Rule added\nRule added (v6)' ]]; then
        ufw --force delete allow "$port/tcp" || warn "Проверьте правило UFW для $port/tcp."
    elif [[ $state == active ]]; then
        warn "Проверьте правило UFW для $port/tcp."
    fi
    return 1
}

# Храним только номер из последней успешной настройки. Адрес панели здесь не нужен.
remember_node_port() (
    local tmp
    valid_port "$1" || return 1
    umask 077
    mkdir -p -- "$STATE_DIR" || return 1
    tmp=$(mktemp "$STATE_DIR/.remnanode-port.XXXXXXXX") || return 1
    if ! printf '%s\n' "$1" > "$tmp" || ! mv -fT -- "$tmp" "$STATE_DIR/remnanode-port"; then
        rm -f -- "$tmp"
        return 1
    fi
)

saved_node_port() {
    local file="$STATE_DIR/remnanode-port" port
    [[ -f $file && ! -L $file && -r $file ]] || return 1
    port=$(<"$file") || return 1
    valid_port "$port" || return 1
    printf '%s\n' "$port"
}

# В старых версиях правило ноды не имело метки. Даже единственное совпадение
# может принадлежать другой службе, поэтому показываем его только как подсказку.
possible_node_port() {
    local rules line port ip found='' ssh='' session=${SSH_CONNECTION:-}
    local rule='^[[:space:]]*([0-9]+)/tcp[[:space:]]+ALLOW([[:space:]]+IN)?[[:space:]]+([0-9.]+)(/32)?[[:space:]]*$'
    has ufw || return 1
    rules=$(LC_ALL=C ufw status 2>/dev/null) || return 1
    [[ ${rules%%$'\n'*} == 'Status: active' ]] || return 1
    if [[ -r $SSH_CONFIG ]] && has sshd; then
        ssh=$(ssh_ports "$SSH_CONFIG" 2>/dev/null) || ssh=''
    fi
    while IFS= read -r line; do
        [[ $line =~ $rule ]] || continue
        port=${BASH_REMATCH[1]} ip=${BASH_REMATCH[3]}
        valid_port "$port" || continue
        valid_panel_ipv4 "$ip" || continue
        case "$port" in 22|80|443|"${session##* }") continue ;; esac
        [[ $'\n'$ssh$'\n' != *$'\n'"$port"$'\n'* ]] || continue
        [[ -z $found || $found == "$port" ]] || return 1
        found=$port
    done <<< "$rules"
    [[ -n $found ]] || return 1
    printf '%s\n' "$found"
}

show_node_port() {
    local port
    if port=$(saved_node_port); then
        printf '  %sПорт RemnaNode для панели Remnawave (пункт 4): %s%s%s/TCP%s\n' \
            "$accent" "$bold" "$green" "$port" "$reset"
    elif port=$(possible_node_port); then
        warn "Возможный порт RemnaNode по правилам UFW: $port/TCP. Сверьте с панелью."
    else
        step 'Порт RemnaNode неизвестен. Сверьте его с панелью Remnawave.'
    fi
}

configure_ufw() {
    local detected='' current='' ssh_port node_port port panel_ip cleanup_22=no
    local -a allowed
    step 'Определяю порт SSH для настройки UFW...'
    if has sshd; then detected=$(ssh_ports "$SSH_CONFIG" 2>/dev/null) || detected=''; fi
    if [[ -n ${SSH_CONNECTION:-} ]]; then
        current=${SSH_CONNECTION##* }
        valid_port "$current" || current=''
    fi
    if [[ $detected == *$'\n'* ]]; then
        printf '  Порты из настроек SSH: %s\n' "${detected//$'\n'/, }"
    fi
    warn 'Проверьте порт SSH. UFW включится сразу после ввода адреса панели.'
    warn 'Пробросы портов Docker могут обходить UFW.'
    field_hint "${detected:+Enter — принять порт в скобках}"
    ssh_port=$(read_port 'Введите порт SSH' "${detected%%$'\n'*}") || return $?
    allowed=("$ssh_port")
    if [[ $detected == "$ssh_port" ]] && ssh_on_new_port "$ssh_port"; then
        cleanup_22=yes
    fi
    if [[ $current == 22 && $cleanup_22 == yes ]]; then
        step "SSH уже слушает порт $ssh_port. Для старой сессии порт 22 заново не открою."
    elif [[ -n $current && $current != "$ssh_port" ]]; then
        allowed+=("$current")
        warn "Сохраню доступ и к порту текущей сессии ($current)."
    fi
    while :; do
        node_port=$(read_port 'Введите порт RemnaNode' '') || return $?
        if [[ " 80 443 ${allowed[*]} " != *" $node_port "* ]]; then break; fi
        warn 'Порт ноды должен отличаться от общедоступных портов SSH, HTTP и HTTPS.'
    done
    while :; do
        ask_field panel_ip 'Введите IPv4-адрес панели Remnawave' || return $?
        if valid_panel_ipv4 "$panel_ip"; then break; fi
        warn 'Введите один IPv4-адрес панели без порта, маски подсети и ведущих нулей.'
    done
    printf 'Входящие TCP: SSH (%s), 80 и 443. Для %s — разрешение с %s.\n' \
        "${allowed[*]}" "$node_port" "$panel_ip"
    printf 'Исходящие TCP: запрет 25, 465, 587.\n'
    if [[ $cleanup_22 == yes ]]; then
        step 'Если порт 22 свободен, после включения UFW уберу общее разрешение 22/tcp.'
    fi
    ensure_command ufw || return 1
    step 'Открываю доступ по SSH и добавляю правила UFW...'
    for port in "${allowed[@]}"; do ufw allow "$port/tcp" || return 1; done
    ufw allow 443/tcp &&
        ufw allow from "$panel_ip" proto tcp to any port "$node_port" &&
        ufw allow 80/tcp &&
        ufw deny out 25/tcp &&
        ufw deny out 465/tcp &&
        ufw deny out 587/tcp || return 1
    step 'Включаю UFW...'
    ufw --force enable || return 1
    ok 'Правила добавлены, UFW включён.'
    if [[ $cleanup_22 == yes ]]; then remove_default_ssh_rule "$ssh_port"; fi
    remember_node_port "$node_port" || warn "Не удалось запомнить порт RemnaNode $node_port для пункта 7."
    ufw status numbered || warn 'Не удалось вывести список правил. Проверьте его командой ufw status numbered.'
}

follow_logs() {
    local status=0 interrupted=0
    step 'Открываю логи. Ctrl+C завершит просмотр.'
    trap 'interrupted=1' INT
    docker compose logs -f "$@" || status=$?
    trap - INT
    (( interrupted || status == 130 || status == 0 ))
}

require_compose() {
    docker compose version >/dev/null 2>&1 || {
        fail 'Нужен Docker с плагином Compose. Для установки выберите пункт 7.'
        return 1
    }
    docker info >/dev/null || { fail 'Проверьте, запущен ли Docker.'; return 1; }
}

node_compose_file() {
    local file
    for file in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do
        if [[ -f $NODE_DIR/$file ]]; then
            printf '%s\n' "$file"
            return 0
        fi
    done
    return 1
}

prepare_node_compose() {
    # Установка и перезапуск выполняются в отдельных подоболочках.
    # Все последующие команды Compose должны использовать проверенный файл.
    export COMPOSE_FILE="$1"
    step "Проверяю $COMPOSE_FILE..."
    docker compose config -q
}

restart_node() (
    local choice file
    menu_item 1 'Обычный перезапуск'
    menu_item 2 'Перезапуск с pull и просмотром логов'
    field_hint
    ask_field choice 'Выберите режим' || return $?
    case "$choice" in
        '') return "$CANCELLED" ;;
        1|2) ;;
        *) fail 'Неизвестный режим.'; return 1 ;;
    esac
    step 'Проверяю Docker и конфигурацию ноды...'
    cd "$NODE_DIR" || return 1
    if ! file=$(node_compose_file); then
        fail "Не найден файл Compose в $NODE_DIR."
        return 1
    fi
    require_compose && prepare_node_compose "$file" || return 1
    step 'Останавливаю RemnaNode...'
    docker compose down || return 1
    if [[ $choice == 2 ]]; then step 'Загружаю свежие образы...'; fi
    if [[ $choice == 2 ]] && ! docker compose pull; then
        warn 'Ошибка pull. Пробую запустить ноду с локальными образами.'
        docker compose up -d --pull never || warn 'Нода остановлена. Проверьте Docker.'
        return 1
    fi
    step 'Запускаю RemnaNode...'
    docker compose up -d || return 1
    ok 'RemnaNode запущена.'
    if [[ $choice == 2 ]]; then follow_logs; fi
)

read_root_cron() {
    if ! LC_ALL=C crontab -l > "$WORK/crontab" 2> "$WORK/cron-error"; then
        if ! grep -Fxq 'no crontab for root' "$WORK/cron-error"; then
            cat "$WORK/cron-error" >&2
            fail 'Не удалось прочитать расписание root.'
            return 1
        fi
        : > "$WORK/crontab" || return 1
    fi
}

show_cron_tasks() {
    if ! has crontab; then
        warn 'Команда crontab не найдена. Для установки cron выберите режим 1 или 3.'
        return 0
    fi
    read_root_cron || return 1
    step 'Задачи cron пользователя root по времени сервера'
    awk '
        !NF || /^[[:space:]]*#/ || /^[[:space:]]*[[:alpha:]_][[:alnum:]_]*[[:space:]]*=/ {next}
        {print; found=1}
        END {if (!found) print "  У root пока нет задач в cron."}
    ' "$WORK/crontab"
}

# Удаляем только точные совпадения. Чужие задания в те же часы сохраняются.
write_cron() {
    local update='0 3 * * 3 /usr/bin/apt-get update -qq && /usr/bin/apt-get upgrade -y'
    local reboot='15 3 * * 2 /sbin/reboot'
    local legacy='0 4 * * * /sbin/reboot'
    local existing="$WORK/crontab" pending="$WORK/new-crontab"
    read_root_cron || return 1
    awk -v u="$update" -v r="$reboot" -v l="$legacy" \
        '$0 != u && $0 != r && $0 != l' "$existing" > "$pending" || return 1
    printf '%s\n' "$update" >> "$pending" || return 1
    if [[ $1 == yes ]]; then printf '%s\n' "$reboot" >> "$pending" || return 1; fi
    if ! cmp -s "$existing" "$pending"; then
        if [[ -s $existing ]]; then backup_file "$existing" >/dev/null || return 1; fi
        crontab - < "$pending" || return 1
    fi
    show_cron_tasks
}

configure_cron() {
    local choice reboot=no
    step 'Варианты 1 и 3 — обновления по средам в 03:00 по времени сервера.'
    warn 'Оба варианта уберут прежнюю ежедневную перезагрузку в 04:00.'
    menu_item 1 'Только обновления, убрать еженедельную перезагрузку'
    menu_item 2 'Посмотреть задачи в cron' 'root · только просмотр'
    menu_item 3 'Обновления и перезагрузка по вторникам в 03:15'
    field_hint
    ask_field choice 'Выберите действие' || return $?
    case "$choice" in
        '') return "$CANCELLED" ;;
        2) show_cron_tasks; return $? ;;
        1) ;;
        3) reboot=yes ;;
        *) fail 'Неизвестное действие.'; return 1 ;;
    esac
    step 'Проверяю и при необходимости устанавливаю sudo и cron...'
    apt-get update -qq && apt-get install -y sudo cron || return 1
    step 'Включаю cron и обновляю расписание...'
    systemctl enable --now cron && write_cron "$reboot"
}

install_node() (
    local file
    show_node_port
    step 'Проверяю зависимости RemnaNode...'
    if ! has docker; then
        warn 'Docker не найден.'
        step 'Начинаю установку Docker...'
        download_script "$DOCKER_URL" "$WORK/get-docker.sh" &&
            sh "$WORK/get-docker.sh" || return 1
    elif ! docker compose version >/dev/null 2>&1; then
        warn 'Плагин Docker Compose не найден.'
        step 'Устанавливаю docker-compose-plugin...'
        apt-get update -qq && apt-get install -y docker-compose-plugin || return 1
    else
        ok 'Docker и Compose уже установлены.'
    fi
    ensure_command nano || return 1
    if ! docker info >/dev/null 2>&1; then
        step 'Запускаю службу Docker...'
        systemctl start docker || return 1
    fi
    require_compose || return 1
    mkdir -p "$NODE_DIR" && cd "$NODE_DIR" || return 1
    umask 077
    if file=$(node_compose_file); then
        backup_file "$NODE_DIR/$file" >/dev/null || return 1
    else
        file=docker-compose.yml
    fi
    step "Вставьте конфигурацию из панели в $file. Сохраните её через Ctrl+O, Enter, Ctrl+X."
    nano "$file" || return 1
    [[ -s $file ]] || { fail "Файл $file пуст. Запуск отменён."; return 1; }
    chmod 600 "$file" || return 1
    prepare_node_compose "$file" || return 1
    step 'Запускаю ноду...'
    docker compose up -d || return 1
    ok 'RemnaNode запущена.'
    follow_logs -t
)

create_rotation() {
    printf '%s/remnanode/*.log {\n' "$LOG_ROOT"
    cat <<'ROTATION'
    size 50M
    rotate 5
    compress
    missingok
    notifempty
    copytruncate
}
ROTATION
}

setup_logrotate() {
    if [[ -L $ROTATE_CONFIG || ( -e $ROTATE_CONFIG && ! -f $ROTATE_CONFIG ) ]]; then
        fail "Проверьте путь $ROTATE_CONFIG. Изменений нет."
        return 1
    fi
    step 'Готовлю каталог логов и проверяю logrotate...'
    mkdir -p "$LOG_ROOT/remnanode" && ensure_command logrotate || return 1
    step 'Проверяю правила ротации RemnaNode...'
    create_rotation > "$WORK/remnanode" || return 1
    if ! logrotate -d "$WORK/remnanode" > "$WORK/rotation-check" 2>&1; then
        cat "$WORK/rotation-check" >&2
        return 1
    fi
    if [[ -f $ROTATE_CONFIG ]] && ! cmp -s "$WORK/remnanode" "$ROTATE_CONFIG"; then
        backup_file "$ROTATE_CONFIG" >/dev/null || return 1
    fi
    install -m 0644 "$WORK/remnanode" "$ROTATE_CONFIG" || return 1
    ok 'Logrotate настроен. Порог — 50 МБ, хранится до 5 архивов.'
}

clean_node_logs() {
    local dir="$LOG_ROOT/remnanode" found
    local -a archives=( -regex '.*\.log(\.[0-9]+|-[0-9]+)?\.gz' )
    if [[ ! -d $dir ]]; then ok 'Логов RemnaNode пока нет.'; return 0; fi
    found=$(find "$dir" -regextype posix-extended -maxdepth 1 -type f -links 1 \
        \( \( -name '*.log' -size +0c \) -o "${archives[@]}" \) -print -quit) || return 1
    if [[ -z $found ]]; then ok 'Логов RemnaNode для очистки нет.'; return 0; fi
    if ! has logrotate; then
        fail 'Сначала установите logrotate в пункте 8 → 1.'
        return 1
    fi
    warn 'В /var/log/remnanode будут очищены *.log и удалены их архивы .gz.'
    # Используем только правила ноды. В установленном файле могут быть другие пути.
    create_rotation > "$WORK/remnanode" || return 1
    step 'Запускаю ротацию RemnaNode...'
    logrotate -f "$WORK/remnanode" || return 1
    find "$dir" -regextype posix-extended -maxdepth 1 -type f -links 1 "${archives[@]}" -delete || return 1
    ok 'Логи RemnaNode очищены.'
}

clean_system_logs() {
    local file
    local -a logs
    if [[ ! -d $LOG_ROOT ]]; then ok 'В /var/log нет логов для очистки.'; return 0; fi
    # Каталог ноды обрабатывает только пункт 2. Пропускаем архивы и бинарные журналы.
    find "$LOG_ROOT" -xdev -path "$LOG_ROOT/remnanode" -prune -o \
        -type f -links 1 -size +0c \( -name '*.log' -o -name syslog -o -name messages \) \
        -print0 > "$WORK/log-list" || return 1
    mapfile -d '' -t logs < "$WORK/log-list" || return 1
    if (( ${#logs[@]} == 0 )); then ok 'В /var/log нет логов для очистки.'; return 0; fi
    step "Очищаю логи в /var/log. Файлов — ${#logs[@]}."
    printf '    %q\n' "${logs[@]}"
    for file in "${logs[@]}"; do
        # Перед обнулением ещё раз проверяем тип файла и количество ссылок.
        if ! find "$file" -maxdepth 0 -type f -links 1 -exec truncate -c -s 0 -- {} +; then
            fail 'Очистка прервана. Часть файлов могла быть обнулена.'
            return 1
        fi
    done
    ok 'Выбранные логи в /var/log очищены.'
}

configure_logrotate() {
    local choice configured=no
    while :; do
        if [[ $configured == yes ]]; then
            step 'Логи сохранены. Что сделать дальше?'
            menu_item 1 'Оставить логи без изменений'
        else
            menu_item 1 'Настроить logrotate' 'без очистки логов'
        fi
        menu_item 2 'Очистить логи RemnaNode' 'logrotate · логи и архивы'
        menu_item 3 'Очистить логи в /var/log' 'кроме RemnaNode'
        warn 'Варианты 2 и 3 сразу очищают выбранные логи. Восстановить их нельзя.'
        field_hint 'Enter — вернуться в меню'
        ask_field choice 'Выберите действие' || return $?
        case "$choice" in
            '') return "$CANCELLED" ;;
            1|2)
                if [[ $choice == 1 && $configured == yes ]]; then return "$CANCELLED"; fi
                if [[ -L $LOG_ROOT/remnanode ]]; then
                    fail 'Каталог логов RemnaNode является ссылкой. Проверьте путь.'
                    return 1
                fi
                if [[ $choice == 2 ]]; then clean_node_logs; return $?; fi
                setup_logrotate || return $?
                configured=yes ;;
            3) clean_system_logs; return $? ;;
            *) warn 'Введите 1, 2 или 3.' ;;
        esac
    done
}

install_multitest() {
    step 'Начинаю установку multitest...'
    printf '  %s%s%s\n' "$dim" "$MULTITEST_URL" "$reset"
    download_script "$MULTITEST_URL" "$WORK/multitest" &&
        install_command "$WORK/multitest" multitest
}

# Меняем только знакомый запрос пути во временной копии. Не передаём
# готовые ответы через stdin, чтобы остальные вопросы остались интерактивными.
prepare_tblocker() {
    local line prompt='read -p "Enter the path to the log file to monitor: " log_file_path'
    line=$(grep -Fnx "$prompt" "$1" | cut -d: -f1) || line=''
    if [[ ! $line =~ ^[0-9]+$ ]]; then
        warn 'Запрос пути в установщике изменился. При необходимости введите /var/log/remnanode/access.log вручную.'
        return 0
    fi
    {
        head -n "$((line - 1))" "$1" || return 1
        cat <<'LOG_PROMPT' || return 1
printf '%s' '  Введите путь к логу Xray [/var/log/remnanode/access.log]: ' >&2
IFS= read -r log_file_path || exit 1
log_file_path=${log_file_path:-/var/log/remnanode/access.log}
LOG_PROMPT
        tail -n "+$((line + 1))" "$1" || return 1
    } > "$1.new" || return 1
    bash -n "$1.new" && mv -f -- "$1.new" "$1"
}

install_tblocker() (
    step 'Проверяю журнал доступа для tblocker...'
    printf '  Установщик tblocker: %s%s%s\n' "$accent" "$TBLOCKER_URL" "$reset"
    step 'В запросе пути нажмите Enter для /var/log/remnanode/access.log или укажите свой файл.'
    step 'Файрвол — 1 для iptables.'
    if [[ ! -f $LOG_ROOT/remnanode/access.log ]]; then
        warn 'Файл access.log пока не найден. Проверьте журнал Xray и том Docker.'
    fi
    step 'Начинаю установку tblocker...'
    cd "$WORK" && download_script "$TBLOCKER_URL" "$WORK/tblocker.sh" || return 1
    prepare_tblocker "$WORK/tblocker.sh" || return 1
    bash "$WORK/tblocker.sh" || return 1
    step 'Проверяю состояние службы tblocker...'
    systemctl --no-pager status tblocker
)

# Изменяем только стандартные секции IPv4. У неизвестного формата нет безопасного
# автоматического преобразования: в этом случае оставляем файл нетронутым.
build_icmp_rules() {
    awk -v report="${2:-no}" '
        function finish() {
            if (section == "input" && input_count && !source_quench)
                if (!report_only) print "-A ufw-before-input -p icmp --icmp-type source-quench -j DROP"
            section = ""
        }
        BEGIN {report_only = (report == "status")}
        /^# ok icmp codes? for INPUT[[:space:]]*$/ {
            finish(); section = "input"; input_sections++; if (!report_only) print; next
        }
        /^# ok icmp codes? for FORWARD[[:space:]]*$/ {
            if (section == "input") { finish(); if (!report_only) print "" }
            section = "forward"; forward_sections++; if (!report_only) print; next
        }
        section && $1 == "-A" && $2 == "ufw-before-" section &&
            $3 == "-p" && $4 == "icmp" && $5 == "--icmp-type" &&
            $7 == "-j" && ($8 == "ACCEPT" || $8 == "DROP") {
                if (section == "input") {
                    input_count++
                    if ($6 == "source-quench") source_quench++
                } else forward_count++
                if (report_only) {actions[$8]++; next}
                $8 = "DROP"
                print; next
        }
        { finish(); if (!report_only) print }
        END {
            finish()
            if (input_sections != 1 || forward_sections != 1 || !input_count || !forward_count)
                exit 1
            if (report_only) {
                if (!actions["DROP"]) print "accept"
                else if (!actions["ACCEPT"]) print "drop"
                else print "mixed"
            }
        }
    ' "$1"
}

disable_icmp() {
    local original staged="$WORK/before.rules"
    step 'Проверяю состояние UFW и правила ICMP...'
    if ! has ufw || [[ $(ufw_state) != active || ! -f $UFW_RULES ]]; then
        fail 'Сначала настройте и включите UFW в пункте 4.'
        return 1
    fi
    if ! build_icmp_rules "$UFW_RULES" > "$staged"; then
        fail 'Стандартные блоки INPUT и FORWARD не найдены. Файл не изменён.'
        return 1
    fi
    if cmp -s "$UFW_RULES" "$staged"; then
        ok 'Правила ICMP уже настроены.'
        return 0
    fi
    warn 'В блоках ICMP для INPUT и FORWARD (IPv4) ACCEPT сменится на DROP.'
    warn 'Это затронет ping и служебные сообщения, в том числе определение MTU.'
    step 'Проверяю и применяю правила IPv4...'
    if has iptables-restore; then iptables-restore --test --noflush < "$staged" || return 1; fi
    original=$(backup_file "$UFW_RULES") || return 1
    if cp -- "$staged" "$UFW_RULES" && ufw reload; then
        ok 'Изменены правила ICMP для IPv4. UFW перезагружен.'
    else
        warn 'Ошибка UFW. Восстанавливаю предыдущие правила.'
        if ! cp -p -- "$original" "$UFW_RULES" || ! ufw reload; then
            warn "Проверьте UFW вручную! Копия: $original"
        fi
        return 1
    fi
}

bbr_defaults() {
    local values
    values=$(sysctl -n net.ipv4.tcp_congestion_control net.core.default_qdisc 2>/dev/null) || return 1
    [[ $values =~ ^[[:alnum:]_-]+$'\n'[[:alnum:]_-]+$ ]] || return 1
    printf '%s\n' "${values/$'\n'/ }"
}

enable_bbr_cake() (
    local old cc queue saved='' staged='' changed_cc=no changed_queue=no
    if ! old=$(bbr_defaults); then
        fail 'Нет доступа к параметрам TCP или очереди ядра. Изменений нет.'
        return 1
    fi
    read -r cc queue <<< "$old"
    step "Сейчас по умолчанию TCP — $cc, очередь — $queue."
    saved="# maicontrol BBR + CAKE (previous: $cc $queue)"
    if [[ -L $BBR_RULES || ( -e $BBR_RULES && ! -f $BBR_RULES ) ]]; then
        fail "Проверьте путь $BBR_RULES. Изменений нет."
        return 1
    fi
    if [[ -f $BBR_RULES ]]; then
        IFS= read -r saved < "$BBR_RULES" || return 1
        if [[ $saved != '# maicontrol BBR + CAKE (previous: '*')' ]]; then
            fail "Файл $BBR_RULES уже занят. Изменений нет."
            return 1
        fi
    fi
    printf '%s\n' "$saved" 'net.core.default_qdisc=cake' 'net.ipv4.tcp_congestion_control=bbr' \
        > "$WORK/bbr.conf" || return 1
    if [[ -f $BBR_RULES ]]; then
        if ! cmp -s "$WORK/bbr.conf" "$BBR_RULES"; then
            fail "В $BBR_RULES есть другие настройки. Изменений нет."
            return 1
        fi
        if [[ $old == 'bbr cake' ]]; then
            ok 'BBR и CAKE уже включены, параметры сохранены.'
            return 0
        fi
    fi
    step 'Изменятся настройки по умолчанию. Активные интерфейсы не перезапускаются.'
    # Модули могут быть встроены в ядро. Проверяем результат через sysctl.
    if has modprobe; then
        if [[ $cc != bbr ]]; then modprobe tcp_bbr 2>/dev/null || :; fi
        if [[ $queue != cake ]]; then modprobe sch_cake 2>/dev/null || :; fi
    fi
    # shellcheck disable=SC2329,SC2317 # Обработчик незавершённых изменений.
    rollback_bbr() {
        warn 'Не удалось включить BBR + CAKE. Возвращаю прежние параметры.'
        if [[ -n $staged ]]; then rm -f -- "$staged"; fi
        if [[ $changed_cc == yes ]]; then
            sysctl -q -w "net.ipv4.tcp_congestion_control=$cc" || warn "Проверьте TCP, раньше был $cc."
        fi
        if [[ $changed_queue == yes ]]; then
            sysctl -q -w "net.core.default_qdisc=$queue" || warn "Проверьте очередь, раньше была $queue."
        fi
        [[ $(bbr_defaults) == "$old" ]] || warn 'Не удалось подтвердить откат. Проверьте sysctl.'
    }
    trap rollback_bbr EXIT
    step 'Применяю параметры и проверяю поддержку ядром...'
    if [[ $queue != cake ]]; then
        sysctl -q -w net.core.default_qdisc=cake || return 1
        changed_queue=yes
    fi
    if [[ $cc != bbr ]]; then
        sysctl -q -w net.ipv4.tcp_congestion_control=bbr || return 1
        changed_cc=yes
    fi
    [[ $(bbr_defaults) == 'bbr cake' ]] || return 1
    if [[ ! -e $BBR_RULES ]]; then
        mkdir -p -- "${BBR_RULES%/*}" || return 1
        staged=$(mktemp "${BBR_RULES%/*}/.maicontrol-bbr.XXXXXXXX") || return 1
        install -m 0644 "$WORK/bbr.conf" "$staged" && mv -nT -- "$staged" "$BBR_RULES" || return 1
        [[ ! -e $staged ]] || return 1
    fi
    cmp -s "$WORK/bbr.conf" "$BBR_RULES" || return 1
    trap - EXIT
    ok 'BBR и CAKE выбраны по умолчанию. Настройки сохранены в sysctl.d.'
)

# Значение all/disable_ipv6 не всегда совпадает с флагами интерфейсов.
ipv6_state() {
    local file value enabled=0 disabled=0
    for file in "$IPV6_CONF"/*/disable_ipv6; do
        case "$file" in
            "$IPV6_CONF/all/disable_ipv6"|"$IPV6_CONF/default/disable_ipv6") continue ;;
        esac
        [[ -r $file ]] && read -r value < "$file" || return 1
        case "$value" in
            0) enabled=1 ;;
            1) disabled=1 ;;
            *) return 1 ;;
        esac
    done
    if (( enabled && disabled )); then echo partial
    elif (( enabled )); then echo enabled
    elif (( disabled )); then echo disabled
    else return 1
    fi
}

write_ipv6_files() {
    cat > "$WORK/ipv6.conf" <<'SYSCTL' || return 1
# maicontrol
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.all.disable_ipv6 = 1
SYSCTL
    # Повторяем после настройки сети, если сетевой менеджер включил IPv6 при загрузке.
    cat > "$WORK/maicontrol-ipv6.service" <<UNIT
[Unit]
Description=Apply maicontrol IPv6 settings after network setup
Wants=network-online.target
After=network-online.target
ConditionPathExists=$IPV6_RULES
ConditionPathExists=$IPV6_CONF/all/disable_ipv6

[Service]
Type=oneshot
ExecStart=/sbin/sysctl -q -p $IPV6_RULES

[Install]
WantedBy=multi-user.target
UNIT
}

disable_ipv6() (
    local state file value expected unit=${IPV6_UNIT##*/} enabled=no
    local added_rules=no added_unit=no enabling=no applying=no
    local -a paths=() values=()
    step 'Проверяю состояние IPv6 на сетевых интерфейсах...'
    if ! state=$(ipv6_state) || [[ ! -r $IPV6_CONF/default/disable_ipv6 ]]; then
        fail 'Параметры IPv6 недоступны. Изменений нет.'
        return 1
    fi
    if [[ ${SSH_CONNECTION:-} == *:* || ${SSH_CLIENT:-} == *:* ]]; then
        fail 'SSH использует IPv6. Подключитесь по IPv4 или через консоль хостинга.'
        return 1
    fi
    write_ipv6_files || return 1
    for file in "$IPV6_RULES" "$IPV6_UNIT"; do
        expected="$WORK/ipv6.conf"
        if [[ $file == "$IPV6_UNIT" ]]; then expected="$WORK/maicontrol-ipv6.service"; fi
        if [[ -L $file ]] || { [[ -e $file ]] && ! cmp -s "$expected" "$file"; }; then
            fail "Файл $file уже существует с другими настройками. Изменений нет."
            return 1
        fi
    done
    if [[ $(systemctl is-enabled "$unit" 2>/dev/null) == enabled ]]; then enabled=yes; fi
    if [[ $state == disabled && $(<"$IPV6_CONF/default/disable_ipv6") == 1 &&
          -f $IPV6_RULES && -f $IPV6_UNIT && $enabled == yes ]]; then
        ok 'IPv6 уже выключен. Настройка сохранена для следующих загрузок.'
        return 0
    fi
    warn 'Отключение удалит IPv6-адреса и маршруты на всех интерфейсах, включая lo.'
    warn 'Продолжайте только через IPv4 или консоль. Проверьте доступность DNS и ноды по IPv4.'
    ensure_command sysctl procps || return 1
    # Сохраняем флаги для отката. Сначала all, затем индивидуальные настройки.
    paths=("$IPV6_CONF/all/disable_ipv6")
    for file in "$IPV6_CONF"/*/disable_ipv6; do
        if [[ $file != "${paths[0]}" ]]; then paths+=("$file"); fi
    done
    for file in "${paths[@]}"; do
        if ! read -r value < "$file" || [[ $value != [01] ]]; then return 1; fi
        values+=("$value")
    done
    # shellcheck disable=SC2329,SC2317 # Обработчик EXIT для незавершённых изменений.
    rollback_ipv6() {
        local i
        warn 'Не удалось отключить IPv6. Отменяю изменения...'
        if [[ $applying == yes ]]; then
            for i in "${!paths[@]}"; do
                file=${paths[i]}
                if [[ -e $file && $(<"$file") != "${values[i]}" ]]; then
                    printf '%s\n' "${values[i]}" > "$file" || warn "Проверьте $file."
                fi
            done
            warn 'Проверьте адреса и маршруты IPv6. Для их восстановления может понадобиться перезапуск сети.'
        fi
        if [[ $enabling == yes ]]; then systemctl disable "$unit" || warn "Проверьте $unit."; fi
        if [[ $added_unit == yes ]]; then rm -f -- "$IPV6_UNIT"; fi
        if [[ $added_rules == yes ]]; then rm -f -- "$IPV6_RULES"; fi
        if [[ $added_unit == yes ]]; then systemctl daemon-reload || warn 'Проверьте systemd.'; fi
    }
    trap rollback_ipv6 EXIT
    step 'Сохраняю параметры IPv6 в sysctl.d и включаю их применение при загрузке...'
    if [[ ! -e $IPV6_RULES ]]; then
        install -D -m 0644 "$WORK/ipv6.conf" "$IPV6_RULES" || return 1
        added_rules=yes
    fi
    if [[ ! -e $IPV6_UNIT ]]; then
        install -D -m 0644 "$WORK/maicontrol-ipv6.service" "$IPV6_UNIT" || return 1
        added_unit=yes
    fi
    systemctl daemon-reload || return 1
    if [[ $enabled == no ]]; then
        enabling=yes
        systemctl enable "$unit" || return 1
    fi
    [[ $(systemctl is-enabled "$unit") == enabled ]] || return 1
    step 'Отключаю IPv6 и проверяю каждый интерфейс...'
    applying=yes
    sysctl -q -p "$IPV6_RULES" || return 1
    [[ $(ipv6_state) == disabled && $(<"$IPV6_CONF/default/disable_ipv6") == 1 ]] || return 1
    trap - EXIT
    ok 'IPv6 выключен. Настройка сохранена для следующих загрузок.'
)

screen_cols=80
screen_rows=30

measure_terminal() {
    local size=''
    if [[ -t 0 ]] && has stty; then size=$(stty size 2>/dev/null) || size=''; fi
    read -r screen_rows screen_cols <<< "${size:-${LINES:-30} ${COLUMNS:-80}}"
    [[ $screen_cols =~ ^[1-9][0-9]{0,3}$ ]] || screen_cols=80
    [[ $screen_rows =~ ^[1-9][0-9]{0,3}$ ]] || screen_rows=30
}

show_logo() {
    printf '%s\n' \
        "   ${green}██▄    ▄██    █▄ ▄█ ▄▀▀▀▄ ▀█▀ ${accent}▄▀▀▀▀ ▄▀▀▀▄ █▄  █ ▀▀█▀▀ █▀▀▀▄ ▄▀▀▀▄ █${reset}" \
        "  ${green}▄█▀▀▀▀▀▀▀▀█▄   █ █ █ █▄▄▄█  █  ${accent}█     █   █ █▀▄ █   █   █▄▄▄▀ █   █ █${reset}" \
        " ${violet}▀██  ${yellow}█  █${violet}  ██▀  ${green}█   █ █   █  █  ${violet}█     █   █ █  ██   █   █ ▀▄  █   █ █${reset}" \
        "   ${violet}▀▀██████▀▀    ${green}▀   ▀ ▀   ▀ ▀▀▀ ${violet} ▀▀▀▀  ▀▀▀  ▀   ▀   ▀   ▀   ▀  ▀▀▀  ▀▀▀▀▀${reset}"
}

section_title() {
    # Считаем буквы, а не байты, даже если SSH-сессия использует локаль C.
    local LC_ALL=C.UTF-8
    local color=$1 label=$2 width=$((screen_cols - 4)) rule
    if (( width > 72 )); then width=72; fi
    local rest=$((width - ${#label} - 4))
    if (( rest < 0 )); then rest=0; fi
    printf -v rule '%*s' "$rest" ''
    printf '  %s━━ %s%s%s %s%s%s\n' "$color" "$bold" "$label" "$reset" "$dim" "${rule// /─}" "$reset"
}

menu_item() {
    local LC_ALL=C.UTF-8
    local number=$1 label=$2 hint=${3:-} key=$green note=${5:-$dim} after_key=$reset
    # Оставляем место для статуса в узком терминале.
    if (( screen_cols < 51 )); then
        case "$label" in
            'Настроить и включить UFW') label='Включить UFW' ;;
            'Настроить ротацию логов') label='Ротация логов' ;;
            'Отключить ICMP для IPv4') label='Отключить ICMPv4' ;;
            'Перезапустить RemnaNode') label='Рестарт RemnaNode' ;;
        esac
    fi
    if [[ $number == 0 ]]; then key=$red; fi
    if [[ $number == "$uninstall_item" ]]; then
        # Номер и название пункта удаления целиком красные.
        key=$red
        after_key=''
    fi
    if [[ $number == 3 ]]; then note=$accent; fi
    printf '  %s%2s)%s  %s' "$key" "$number" "$after_key" "$label"
    if [[ -n $hint ]]; then
        if (( screen_cols >= 68 && ${#label} < 32 )); then
            printf '%*s%s%s' "$((32 - ${#label}))" '' "$note" "$hint"
        elif [[ -n ${4:-} ]]; then
            printf ' %s· %s' "$note" "$4"
        fi
    fi
    printf '%s\n' "$reset"
}

# Одинаковые подписи в главном меню и перед выполнением действия.
menu_labels=(
    'Выход'
    'Сменить пароль root'
    'Обновить систему'
    'Изменить порт SSH'
    'Настроить и включить UFW'
    'Перезапустить RemnaNode'
    'Настроить расписание'
    'Установить RemnaNode'
    'Настроить ротацию логов'
    'Установить multitest'
    'Ограничить торренты'
    'Отключить ICMP для IPv4'
    'Включить BBR + CAKE'
    'Отключить IPv6'
    'Обновление скрипта'
)
# Удаление всегда идёт после остальных действий, перед выходом.
uninstall_item=${#menu_labels[@]}
menu_labels+=('Удалить maicontrol')

# В меню читаем только локальные данные. Не запускаем apt-get update при отрисовке.
apt_update_count() {
    LC_ALL=C timeout 4s apt list --upgradable 2>/dev/null | awk '
        /^Listing/ || !NF {next}
        /^[a-z0-9][a-z0-9+.:-]*\// {count++; next}
        {bad=1}
        END {if (bad) exit 1; print count+0}
    '
}

system_menu_item() {
    local label=${menu_labels[2]} lists="$APT_STATE/lists" stamp="$APT_STATE/periodic/update-success-stamp"
    local index updated now count
    if (( apt_refresh_time < 0 )); then
        menu_item 2 "$label" 'Ошибка обновления APT' 'Ошибка APT' "$red"
        return
    fi
    index=$(find "$lists" -maxdepth 1 -type f -name '*_Packages*' -size +0c -print -quit 2>/dev/null) || index=''
    if [[ -z $index ]]; then
        menu_item 2 "$label" 'Нет списков APT' 'Нет списков' "$yellow"
        return
    fi
    # Учитываем время обновления списков в этой сессии, даже если файлы не менялись.
    if [[ ! $stamp -nt $lists ]]; then stamp=$lists; fi
    updated=$(stat -c %Y "$stamp" 2>/dev/null) || updated=0
    if (( apt_refresh_time > updated )); then updated=$apt_refresh_time; fi
    now=${EPOCHSECONDS:-$(date +%s)}
    if (( now - updated >= 86400 || updated > now )); then
        menu_item 2 "$label" 'Списки APT устарели' 'Данные старые' "$yellow"
    elif ! count=$(apt_update_count); then
        menu_item 2 "$label" 'Статус APT недоступен' 'Нет данных' "$dim"
    elif (( count > 0 )); then
        menu_item 2 "$label" "Доступно обновлений: $count" "Доступно: $count" "$yellow"
    else
        menu_item 2 "$label" 'Система обновлена' 'Обновлена' "$green"
    fi
}

ssh_menu_item() {
    local ports='' session=${SSH_CONNECTION:-} label=${menu_labels[3]} list compact
    session=${session##* }
    # После смены порта старая SSH-сессия всё ещё указывает на прежний порт.
    if [[ -r $SSH_CONFIG ]] && has sshd; then
        ports=$(ssh_ports "$SSH_CONFIG" 2>/dev/null) || ports=''
    fi
    if valid_port "$ports"; then
        menu_item 3 "$label" "Текущий порт: $ports" "$ports"
    elif [[ $ports == *$'\n'* ]]; then
        list=${ports//$'\n'/, }
        compact=$list
        if (( ${#list} > 12 )); then compact="${ports%%$'\n'*}, …"; fi
        if (( ${#list} > 20 )); then list="${ports%%$'\n'*} и другие"; fi
        menu_item 3 "$label" "Порты: $list" "$compact"
    elif valid_port "$session"; then
        menu_item 3 "$label" "Порт сессии: $session" "сессия $session"
    else
        menu_item 3 "$label" 'Порт не определён' '?'
    fi
}

password_menu_item() {
    local label=${menu_labels[1]} info
    info=$(LC_ALL=C passwd -S root 2>/dev/null) || info=''
    case "$info" in
        'root P '*)  menu_item 1 "$label" 'Пароль задан' 'задан' "$green" ;;
        'root L '*)  menu_item 1 "$label" 'Пароль заблокирован' 'блок.' "$yellow" ;;
        'root NP '*) menu_item 1 "$label" 'Пароль не задан' 'не задан' "$red" ;;
        *)           menu_item 1 "$label" 'Статус пароля недоступен' '?' ;;
    esac
}

menu_ufw_state() {
    if has ufw; then ufw_state 2>/dev/null || echo unknown; else echo missing; fi
}

ufw_menu_item() {
    local label=${menu_labels[4]}
    case "${1:-$(menu_ufw_state)}" in
        missing)  menu_item 4 "$label" 'UFW не установлен' 'нет' "$red" ;;
        active)   menu_item 4 "$label" 'UFW включён' 'вкл.' "$green" ;;
        inactive) menu_item 4 "$label" 'UFW выключен' 'выкл.' "$red" ;;
        *)        menu_item 4 "$label" 'Статус UFW недоступен' '?' ;;
    esac
}

icmp_menu_item() {
    local label=${menu_labels[11]} state=$1
    if [[ $state == active ]]; then
        state=$(build_icmp_rules "$UFW_RULES" status 2>/dev/null) || state=unknown
    fi
    case "$state" in
        accept)   menu_item 11 "$label" 'ICMP разрешён в UFW' 'разрешён' "$red" ;;
        drop)     menu_item 11 "$label" 'ICMP заблокирован в UFW' 'блок.' "$green" ;;
        mixed)    menu_item 11 "$label" 'ICMP частично заблокирован' 'частично' "$yellow" ;;
        missing)  menu_item 11 "$label" 'UFW не установлен' 'нет UFW' "$red" ;;
        inactive) menu_item 11 "$label" 'UFW выключен' 'UFW выкл.' "$yellow" ;;
        *)        menu_item 11 "$label" 'Статус ICMP недоступен' '?' ;;
    esac
}

service_menu_item() {
    local number=$1 unit=$2 label=${menu_labels[$1]} status
    if ! status=$(timeout 2s systemctl show -p LoadState -p ActiveState "$unit.service" 2>/dev/null); then
        [[ $status == *LoadState=not-found* ]] || status=''
    fi
    case "$status" in
        *LoadState=not-found*) menu_item "$number" "$label" "$unit не установлен" 'нет' "$red" ;;
        *ActiveState=active*) menu_item "$number" "$label" "$unit запущен" 'запущен' "$green" ;;
        *ActiveState=inactive*) menu_item "$number" "$label" "$unit остановлен" 'стоп' "$red" ;;
        *ActiveState=failed*) menu_item "$number" "$label" "$unit завершился с ошибкой" 'ошибка' "$red" ;;
        *) menu_item "$number" "$label" "Статус $unit недоступен" '?' ;;
    esac
}

node_menu_item() {
    local label=${menu_labels[5]} states state running=0 total=0
    if ! node_compose_file >/dev/null; then
        menu_item 5 "$label" 'Нет файла Compose' 'нет' "$red"
    elif ! has docker; then
        menu_item 5 "$label" 'Docker не установлен' 'нет Docker' "$red"
    elif ! states=$(timeout 2s docker --host unix:///var/run/docker.sock ps -a \
            --filter "label=com.docker.compose.project.working_dir=$NODE_DIR" --format '{{.State}}' 2>/dev/null); then
        menu_item 5 "$label" 'Статус Docker недоступен' '?'
    elif [[ -z $states ]]; then
        menu_item 5 "$label" 'Контейнеры не найдены' 'нет' "$yellow"
    else
        while read -r state; do
            (( ++total ))
            if [[ $state == running ]]; then (( ++running )); fi
        done <<< "$states"
        if (( running == total )); then
            menu_item 5 "$label" 'RemnaNode запущена' 'запущена' "$green"
        elif (( running )); then
            menu_item 5 "$label" "Контейнеры запущены: $running/$total" "$running/$total" "$yellow"
        else
            menu_item 5 "$label" 'RemnaNode не запущена' 'стоп' "$red"
        fi
    fi
}

node_install_menu_item() {
    local port hint='Нет конфига' compact='нет' color=$red
    if node_compose_file >/dev/null; then hint='Есть конфиг'; compact='конфиг'; color=$green; fi
    if port=$(saved_node_port); then
        hint+=" · Порт из UFW: $port"
        compact=$port
    fi
    menu_item 7 "${menu_labels[7]}" "$hint" "$compact" "$color"
}

rotation_menu_item() {
    local label=${menu_labels[8]}
    if ! has logrotate; then
        menu_item 8 "$label" 'logrotate не установлен' 'нет' "$red"
    elif [[ -s $ROTATE_CONFIG ]] && create_rotation | cmp -s - "$ROTATE_CONFIG"; then
        menu_item 8 "$label" 'Настроена · 50 МБ × 5' 'готово' "$green"
    elif [[ -s $ROTATE_CONFIG ]]; then
        menu_item 8 "$label" 'Другие правила logrotate' 'свои' "$yellow"
    else
        menu_item 8 "$label" 'logrotate есть · нет правил' 'нет правил' "$yellow"
    fi
}

installation_menu_item() {
    local file="$BIN_DIR/$2"
    if [[ -f $file && -x $file ]]; then
        menu_item "$1" "${menu_labels[$1]}" 'Установлен' 'есть' "$green"
    elif [[ -e $file || -L $file ]]; then
        menu_item "$1" "${menu_labels[$1]}" 'Команда недоступна' 'ошибка' "$yellow"
    else
        menu_item "$1" "${menu_labels[$1]}" 'Не установлен' 'нет' "$red"
    fi
}

update_menu_item() {
    local label=${menu_labels[14]} installed
    if [[ $last_update_check != error && -f $BIN_DIR/maicontrol ]] &&
       installed=$(script_version "$BIN_DIR/maicontrol") && [[ $installed != "$VERSION" ]]; then
        menu_item 14 "$label" "Установлена v$installed" "v$installed" "$accent"
        return
    fi
    case "$last_update_check" in
        '')      menu_item 14 "$label" "Запущена v$VERSION" "v$VERSION" "$accent" ;;
        current) menu_item 14 "$label" "v$VERSION · актуальна" 'актуальна' "$green" ;;
        newer)   menu_item 14 "$label" 'Локальная версия новее' 'новее' "$green" ;;
        error)   menu_item 14 "$label" 'Ошибка проверки' 'ошибка' "$red" ;;
        *)       menu_item 14 "$label" "Доступна v$last_update_check" 'есть' "$yellow" ;;
    esac
}

auto_update_menu_item() {
    local label='Автообновление скрипта'
    case "$(auto_update_state)" in
        on) menu_item A "$label" 'Включено · ежедневно' 'вкл.' "$green" ;;
        off|disabled) menu_item A "$label" 'Выключено' 'выкл.' "$dim" ;;
        conflict) menu_item A "$label" 'Другие файлы systemd' 'конфликт' "$yellow" ;;
        partial) menu_item A "$label" 'Сбой · A — отключить' 'сбой' "$yellow" ;;
        *) menu_item A "$label" 'Статус недоступен' '?' ;;
    esac
}

bbr_menu_item() {
    local label=${menu_labels[12]} values cc queue
    if ! values=$(bbr_defaults); then
        menu_item 12 "$label" 'Параметры недоступны' '?'
        return
    fi
    read -r cc queue <<< "$values"
    if [[ $values == 'bbr cake' ]]; then
        menu_item 12 "$label" 'BBR и CAKE включены' 'вкл.' "$green"
    elif [[ $cc == bbr || $queue == cake ]]; then
        menu_item 12 "$label" "Частично · $cc + $queue" 'частично' "$yellow"
    else
        if (( screen_cols < 51 )); then label='BBR + CAKE'; fi
        menu_item 12 "$label" "Сейчас · $cc + $queue" "$cc+$queue" "$red"
    fi
}

ipv6_menu_item() {
    local label=${menu_labels[13]} state
    state=$(ipv6_state 2>/dev/null) || state=unknown
    case "$state" in
        enabled)  menu_item 13 "$label" 'IPv6 включён' 'вкл.' "$red" ;;
        disabled) menu_item 13 "$label" 'IPv6 выключен' 'выкл.' "$green" ;;
        partial)  menu_item 13 "$label" 'IPv6 включён частично' 'частично' "$yellow" ;;
        *)        menu_item 13 "$label" 'Статус IPv6 недоступен' '?' "$dim" ;;
    esac
}

show_menu() {
    local firewall
    measure_terminal
    # Резервируем три заголовка, переключатель A, отступ и строку ввода.
    local spare=$((screen_rows - ${#menu_labels[@]} - 6)) prefix_width
    if (( screen_cols >= 76 && spare >= 2 )); then
        show_logo
        spare=$((spare - 4))
        printf '     %sv%-9s%s' "$yellow" "$VERSION" "$reset"
        prefix_width=15
        if (( spare > 0 )); then
            printf '  %sУправление сервером%s   %s/   Debian · Ubuntu   /   RemnaNode%s' \
                "$bold" "$reset" "$dim" "$reset"
        fi
    else
        printf '  %s[>_]%s  %smai%scontrol%s  %sv%s%s' \
            "$green" "$reset" "$green" "$accent" "$reset" "$violet" "$VERSION" "$reset"
        prefix_width=$((21 + ${#VERSION}))
    fi
    if (( spare <= 0 )); then
        screen_cols=$((screen_cols - prefix_width)) section_title "$accent" 'СЕРВЕР'
    else
        printf '\n'
        if (( spare >= 4 )); then printf '\n'; fi
        section_title "$accent" 'СЕРВЕР'
    fi
    password_menu_item
    system_menu_item
    ssh_menu_item
    firewall=$(menu_ufw_state)
    ufw_menu_item "$firewall"
    if (( spare >= 6 )); then printf '\n'; fi
    if (( spare >= 0 )); then section_title "$violet" 'НОДА И ОБСЛУЖИВАНИЕ'; fi
    node_menu_item
    service_menu_item 6 cron
    node_install_menu_item
    rotation_menu_item
    if (( spare >= 6 )); then printf '\n'; fi
    if (( spare >= -1 )); then section_title "$yellow" 'ИНСТРУМЕНТЫ И СЕТЬ'; fi
    installation_menu_item 9 multitest
    service_menu_item 10 tblocker
    icmp_menu_item "$firewall"
    bbr_menu_item
    ipv6_menu_item
    printf '\n'
    auto_update_menu_item
    update_menu_item
    menu_item "$uninstall_item" "${menu_labels[uninstall_item]}"
    if (( spare >= 1 )); then printf '\n'; fi
    menu_item 0 "${menu_labels[0]}"
    if (( spare >= 3 )); then printf '\n'; fi
}

run_action() {
    if [[ $1 =~ ^[1-9][0-9]?$ ]] && (( $1 <= uninstall_item )); then
        section_title "$accent" "$1  /  ${menu_labels[$1]}"
        printf '\n'
    fi
    case "$1" in
        1) change_password ;;
        2) update_system ;;
        3) edit_ssh ;;
        4) configure_ufw ;;
        5) restart_node ;;
        6) configure_cron ;;
        7) install_node ;;
        8) configure_logrotate ;;
        9) install_multitest ;;
        10) install_tblocker ;;
        11) disable_icmp ;;
        12) enable_bbr_cake ;;
        13) disable_ipv6 ;;
        A|a|А|а|Ф|ф) toggle_auto_update ;;
        14) update_maicontrol menu ;;
        "$uninstall_item") uninstall_from_menu ;;
        *) fail "Выберите пункт от 0 до $uninstall_item или A." ;;
    esac
}

menu_loop() {
    local choice status menu_next='continue'
    while :; do
        if [[ -t 1 && ${TERM:-dumb} != dumb ]]; then printf '\033[H\033[2J'; fi
        show_menu
        read_input choice "${green}❯${reset} ${bold}Выберите пункт${reset} ${accent}[0–$uninstall_item, A]${reset}" || break
        case "$choice" in
            0|q|Q) break ;;
            '') continue ;;
        esac
        printf '\n'
        status=0
        run_action "$choice" || status=$?
        if (( status == CANCELLED )); then continue; fi
        if (( status != 0 )); then
            printf '  %s×  Действие не завершено. Проверьте сообщения выше.%s\n' "$red" "$reset" >&2
        fi
        if [[ $menu_next == exit ]]; then break; fi
        return_prompt || break
        if [[ $menu_next == reload ]]; then
            # exec заменит текущий Bash, поэтому ловушка EXIT не сработает.
            rm -rf -- "${WORK:?}" || return 1
            exec /bin/bash "$BIN_DIR/maicontrol"
        fi
    done
}

main() {
    if (( $# > 1 )); then
        fail 'Слишком много аргументов. Справка: maicontrol --help'
        return 2
    fi
    case "${1:-}" in
        -h|--help)
            printf '%s\n' 'maicontrol — меню для управления Debian/Ubuntu и RemnaNode.' \
                '  maicontrol             Открыть меню' \
                '  maicontrol --preview   Посмотреть меню без изменений' \
                '  maicontrol --version   Показать версию' \
                '  maicontrol update      Установить новую версию с GitHub, если она есть' \
                '  maicontrol uninstall   Удалить команду и сохранить настройки сервера' \
                '  bash maicontrol.sh --install   Установить или обновить'
            return 0 ;;
        -v|--version) printf 'maicontrol %s\n' "$VERSION"; return 0 ;;
        --preview) show_menu; return 0 ;;
        ''|--install|update|uninstall) ;;
        *) fail 'Неизвестный параметр. Справка: maicontrol --help'; return 2 ;;
    esac
    if [[ $OSTYPE != linux* ]] || ! has apt-get || ! has systemctl; then
        fail 'Для работы нужны Debian или Ubuntu с APT и systemd. Просмотр: bash maicontrol.sh --preview'
        return 1
    fi
    if [[ -z ${1:-} && ( ! -t 0 || ! -t 1 ) ]]; then
        fail 'Для работы меню нужен интерактивный терминал.'
        return 1
    fi
    if (( EUID != 0 )); then
        if ! has sudo; then
            fail 'Нет sudo. Войдите под root через su - и повторите команду.'
            return 1
        fi
        # sudo обычно удаляет SSH_CONNECTION. Нужен порт текущей сессии для UFW.
        exec sudo -- /usr/bin/env "SSH_CONNECTION=${SSH_CONNECTION:-}" "SSH_CLIENT=${SSH_CLIENT:-}" /bin/bash "$0" "$@"
    fi
    export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    case "${1:-}" in
        --install) install_command "$0" maicontrol; return $? ;;
        uninstall) uninstall_command; return $? ;;
    esac
    WORK=$(mktemp -d /tmp/maicontrol.XXXXXXXX) || return 1
    trap 'rm -rf -- "${WORK:?}"' EXIT
    if [[ ${1:-} == update ]]; then
        update_maicontrol cli
        return $?
    fi
    menu_loop
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
# maicontrol EOF
