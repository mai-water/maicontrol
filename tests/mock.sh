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
        if [[ $1 == docker-compose.yml ]]; then
            echo 'services: {}' > "$1"
        elif [[ -n ${EDIT_PORT:-} ]]; then
            printf 'Port %s\n' "$EDIT_PORT" > "$1"
        fi ;;
    sshd)
        conf="$TEST_AREA/sshd_config"
        if [[ ${2:-} == -f ]]; then conf=$3; fi
        if grep -q 'invalid' "$conf"; then exit 1; fi
        if [[ $1 == -T ]]; then awk '$1 == "Port" {print "port", $2}' "$conf"; fi ;;
    ss)
        if [[ $2 == -ltnp || ${BUSY_PORT:-} == yes ]]; then
            printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=100,fd=3))\n'
        fi ;;
    ufw)
        if [[ $* == status ]]; then echo "Status: ${FAKE_UFW:-active}"; fi ;;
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
    apt-get|systemctl|logrotate) ;;
    *) exit 99 ;;
esac
