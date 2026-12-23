#!/bin/bash
# Копируется под именами утилит в изолированный каталог теста.
set -eu
: "${TEST_AREA:?}"
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >> "$TEST_AREA/calls"

if [[ ${FAIL_COMMAND:-} == "$cmd $*" ]]; then exit 1; fi
case "$cmd" in
    openssl) echo 'abc1234567890ABCdefghij123456789' ;;
    chpasswd) cat > "$TEST_AREA/password" ;;
    nano)
        [[ $1 == docker-compose.yml ]] || exit 1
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
        if [[ $* == status ]]; then echo "Status: ${FAKE_UFW:-active}"; fi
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
        cat > "$2" <<'INSTALLER'
#!/bin/sh
echo "mock installer" >> "$TEST_AREA/calls"
INSTALLER
        ;;
    docker)
        if [[ $* == 'compose logs -f' && ${STOP_LOGS:-} == yes ]]; then exit 130; fi ;;
    apt)
        [[ $* == 'list --upgradable' ]] || exit 99
        printf 'Listing...\n'
        if [[ -f $TEST_AREA/upgrades ]]; then cat "$TEST_AREA/upgrades"; fi ;;
    apt-get)
        if [[ $* == 'dist-upgrade -y' ]]; then : > "$TEST_AREA/upgrades"; fi ;;
    systemctl|logrotate) ;;
    *) exit 99 ;;
esac
