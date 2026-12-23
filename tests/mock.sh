#!/bin/bash
# Копируется под именами утилит в изолированный каталог теста.
set -eu
: "${TEST_AREA:?}"
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >> "$TEST_AREA/calls"

if [[ ${FAIL_COMMAND:-} == "$cmd $*" ]]; then exit 1; fi
case "$cmd" in
    openssl) echo 'abc1234567890ABCdefghij123456789' ;;
    passwd)
        [[ $* == '-S root' ]] || exit 99
        echo "root ${FAKE_PASSWD:-P} 01/01/2020 0 99999 7 -1" ;;
    chpasswd) cat > "$TEST_AREA/password" ;;
    nano)
        [[ $1 =~ ^(docker-)?compose\.ya?ml$ ]] || exit 1
        echo 'services: {}' > "$1" ;;
    sshd)
        conf="$TEST_AREA/sshd_config"
        if [[ ${2:-} == -f ]]; then conf=$3; fi
        [[ $conf == "$TEST_AREA/"* ]] || exit 1
        if [[ ${FAIL_STAGED:-} == yes && $conf == "$TEST_AREA/work/"* ]]; then exit 1; fi
        if [[ $1 == -T ]]; then
            files=("$conf")
            if grep -Fxq "Include $conf.d/*.conf" "$conf"; then
                shopt -s nullglob
                files+=("$conf.d"/*.conf)
            fi
            awk '
                tolower($1) == "port" {print "port", $2; found=1}
                tolower($1) == "listenaddress" {print "listenaddress", $2}
                END {if (!found) print "port 22"}
            ' "${files[@]}"
        fi ;;
    ss)
        if [[ $2 == -ltnp && $3 == "sport = :${MISSING_LISTENER:-}" ]]; then exit 0; fi
        if [[ $2 == -ltnp || ${BUSY_PORT:-} == yes ]]; then
            printf 'LISTEN 0 128 0.0.0.0:%s 0.0.0.0:* users:(("sshd",pid=100,fd=3))\n' "${3##*:}"
        fi ;;
    ufw)
        if [[ $* == status ]]; then
            echo "Status: ${FAKE_UFW:-active}"
            if [[ -s $TEST_AREA/ufw-22 ]]; then cat "$TEST_AREA/ufw-22"; fi
        fi
        if [[ $* == '--force delete allow 22/tcp' ]]; then : > "$TEST_AREA/ufw-22"; fi
        if [[ $1 == allow ]]; then echo "${UFW_REPLY:-Rule added}"; fi ;;
    iptables-restore) cat >/dev/null ;;
    crontab)
        if [[ $1 == -l ]]; then
            if [[ ! -f $TEST_AREA/installed-cron ]]; then
                echo 'no crontab for root' >&2
                exit 1
            fi
            cat "$TEST_AREA/installed-cron"
        else
            cat > "$TEST_AREA/installed-cron"
        fi ;;
    curl)
        while [[ $1 != -o ]]; do shift; done
        [[ $2 == "$TEST_AREA/"* ]] || exit 1
        if [[ $3 == https://raw.githubusercontent.com/mai-water/maicontrol/main/maicontrol.sh ]]; then
            cp "$TEST_AREA/remote.sh" "$2"
            exit 0
        fi
        if [[ $3 == https://git.new/install ]]; then
            cat > "$2" <<'TBLOCKER'
#!/bin/bash
set -eu
echo "mock installer" >> "$TEST_AREA/calls"
read -p "Enter the path to the log file to monitor: " log_file_path
printf '%s\n' "$log_file_path" > "$TEST_AREA/log-path"
if [[ ! -f $TEST_AREA/log/remnanode/access.log ]]; then
    read -r -p "Create file? " create
    echo "create $create" >> "$TEST_AREA/calls"
fi
read -r -p "Firewall: " firewall
echo "firewall $firewall" >> "$TEST_AREA/calls"
TBLOCKER
            exit 0
        fi
        cat > "$2" <<'INSTALLER'
#!/bin/sh
echo "mock installer" >> "$TEST_AREA/calls"
INSTALLER
        ;;
    docker)
        if [[ $1 == compose && $2 != version && -n ${EXPECT_COMPOSE_FILE:-} ]]; then
            [[ ${COMPOSE_FILE:-} == "$EXPECT_COMPOSE_FILE" && -f $COMPOSE_FILE ]] || exit 99
        fi
        if [[ $1 == --host ]]; then
            [[ $2 == unix:///var/run/docker.sock && $3 == ps ]] || exit 99
            echo "${FAKE_DOCKER-running}"
        fi
        if [[ $* == 'compose logs -f' && ${STOP_LOGS:-} == yes ]]; then exit 130; fi ;;
    apt)
        [[ $* == 'list --upgradable' ]] || exit 99
        printf 'Listing...\n'
        if [[ -f $TEST_AREA/upgrades ]]; then cat "$TEST_AREA/upgrades"; fi ;;
    apt-get)
        if [[ " $* " == *' dist-upgrade '* ]]; then : > "$TEST_AREA/upgrades"; fi ;;
    systemctl)
        case "$*" in
            'show -p UnitFileState -p ActiveState maicontrol-update.timer')
                if [[ -s $TEST_AREA/auto-active ]]; then
                    printf 'UnitFileState=enabled\nActiveState=active\n'
                else
                    printf 'UnitFileState=disabled\nActiveState=inactive\n'
                fi ;;
            'enable --now maicontrol-update.timer')
                [[ -s $TEST_AREA/systemd/maicontrol-update.timer && -s $TEST_AREA/systemd/maicontrol-update.service ]] || exit 99
                echo active > "$TEST_AREA/auto-active" ;;
            'disable --now maicontrol-update.timer') : > "$TEST_AREA/auto-active" ;;
            'stop maicontrol-update.service')
                [[ ! -s $TEST_AREA/auto-active ]] || exit 99
                : > "$TEST_AREA/auto-running" ;;
            'show -p LoadState -p ActiveState '*)
                case "${FAKE_SERVICE:-active}" in
                    missing) printf 'LoadState=not-found\nActiveState=inactive\n' ;;
                    *) printf 'LoadState=loaded\nActiveState=%s\n' "${FAKE_SERVICE:-active}" ;;
                esac ;;
            'enable maicontrol-ipv6.service') echo enabled > "$TEST_AREA/ipv6-unit" ;;
            'disable maicontrol-ipv6.service') echo disabled > "$TEST_AREA/ipv6-unit" ;;
            'is-enabled maicontrol-ipv6.service')
                if [[ -s $TEST_AREA/ipv6-unit ]]; then cat "$TEST_AREA/ipv6-unit"; else echo disabled; exit 1; fi ;;
        esac ;;
    modprobe) [[ $1 == sch_cake || $1 == tcp_bbr ]] || exit 99 ;;
    sysctl)
        case "$*" in
            '-n net.ipv4.tcp_congestion_control net.core.default_qdisc')
                printf '%s\n' "$(<"$TEST_AREA/cc")" "$(<"$TEST_AREA/queue")"
                exit 0 ;;
            '-q -w net.core.default_qdisc='*)
                echo "${3#*=}" > "$TEST_AREA/queue"; exit 0 ;;
            '-q -w net.ipv4.tcp_congestion_control='*)
                if [[ ${IGNORE_BBR:-} != yes ]]; then echo "${3#*=}" > "$TEST_AREA/cc"; fi
                exit 0 ;;
        esac
        [[ $* == "-q -p $TEST_AREA/sysctl.d/99-zz-maicontrol-ipv6.conf" ]] || exit 99
        grep -Fxq 'net.ipv6.conf.default.disable_ipv6 = 1' "$3" || exit 1
        grep -Fxq 'net.ipv6.conf.all.disable_ipv6 = 1' "$3" || exit 1
        for flag in "$TEST_AREA"/ipv6/*/disable_ipv6; do
            if [[ ${IGNORE_IFACE:-} == yes && $flag == */eth0/* ]]; then continue; fi
            echo 1 > "$flag"
        done ;;
    logrotate)
        [[ $2 == "$TEST_AREA/work/remnanode" ]] || exit 99
        grep -Fxq "$TEST_AREA/log/remnanode/*.log {" "$2" || exit 99
        if [[ $1 == -f ]]; then
            for file in "$TEST_AREA/log/remnanode/"*.log; do
                if [[ -s $file && ! -L $file ]]; then
                    cp -- "$file" "$file.1.gz"
                    : > "$file"
                fi
            done
        else
            [[ $1 == -d ]] || exit 99
        fi ;;
    *) exit 99 ;;
esac
