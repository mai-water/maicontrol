<div align="center">

# maicontrol

**Управление сервером и RemnaNode из одного меню в терминале**

[![Релиз](https://img.shields.io/github/v/release/mai-water/maicontrol?label=maicontrol&color=16876b)](https://github.com/mai-water/maicontrol/releases/latest)
[![Проверки Bash](https://github.com/mai-water/maicontrol/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/mai-water/maicontrol/actions/workflows/check.yml)

[Установка](#установка) · [Меню](#меню) · [Настройка сервера](#настройка-сервера) · [Обновление и удаление](#обновление-и-удаление)

</div>

В меню видны текущий порт SSH, доступные обновления, состояние UFW и контейнеров ноды. Статусы обновляются при каждом возврате в меню.

## Установка

Понадобятся **Debian или Ubuntu**, Bash, APT, systemd и доступ к `root` через терминал. Если есть `sudo`, скрипт сам запросит права.

### Если curl уже установлен

Команда скачает последнюю версию из `main` и заменит одноимённый файл `maicontrol.sh` в текущем каталоге.

```bash
curl -q -fL --proto '=https' --connect-timeout 10 --max-time 45 -o maicontrol.sh https://raw.githubusercontent.com/mai-water/maicontrol/main/maicontrol.sh && bash maicontrol.sh --install
```

<details>
<summary><strong>Чистый сервер · установить curl и сертификаты вместе с maicontrol</strong></summary>

Войдите под `root` или выполните `sudo -i`. Скопируйте блок целиком, включая скобки.

```bash
(
  set -e
  echo '[1/3] Проверяю curl и сертификаты...'
  if ! command -v curl >/dev/null || [ ! -s /etc/ssl/certs/ca-certificates.crt ]; then
    apt-get -o APT::Update::Error-Mode=any update
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates
  fi
  echo '[2/3] Скачиваю maicontrol с GitHub...'
  file=$(mktemp)
  trap 'rm -f -- "$file"' EXIT
  curl -q -fL --proto '=https' --connect-timeout 10 --max-time 45 -o "$file" https://raw.githubusercontent.com/mai-water/maicontrol/main/maicontrol.sh
  echo '[3/3] Проверяю файл и запускаю установку...'
  [ "$(tail -n 1 "$file")" = '# maicontrol EOF' ] || { echo 'Файл неполный или неверный.' >&2; exit 1; }
  bash -n "$file"
  bash "$file" --install
)
```

Если установка прервалась, номер шага поможет найти причину. На первом шаге проверьте вывод APT, на втором — доступ к GitHub, на третьем — результат проверки файла.

</details>

### Запуск

Откройте меню из любого каталога

```bash
maicontrol
```

Для установки конкретной версии скачайте скрипт и контрольную сумму из [Releases](https://github.com/mai-water/maicontrol/releases). Посмотреть меню без установки можно командой `bash maicontrol.sh --preview`.

## Меню

<details>
<summary><strong>Показать скриншот меню</strong></summary>

<p align="center">
  <img src=".github/assets/menu.png" width="760" alt="Главное меню maicontrol со статусами SSH, UFW, RemnaNode и других служб">
  <br>
  <em>Пример меню после запуска maicontrol. Порты и статусы зависят от настроек сервера.</em>
</p>

</details>

Введите номер или **A** и нажмите **Enter**. В запросах maicontrol **0** отменяет ввод, в главном меню — закрывает скрипт.

> [!WARNING]
> Действия выполняются без дополнительного подтверждения. **1** сразу меняет пароль root и показывает его один раз. Сохраните пароль до возврата в меню. **8 → 2** и **8 → 3** необратимо очищают логи.

| Пункт | Действие | Что произойдёт |
|:---:|---|---|
| **1** | Пароль root | Сгенерирует новый пароль и выведет его в терминал. |
| **2** | Обновление системы | **Enter** или **1** запускает обновление без перезагрузки. **2** перезагрузит сервер после успешной установки и очистки пакетов. |
| **3** | Порт SSH | Запросит новый порт, проверит конфигурацию и применит её. |
| **4** | UFW | Настроит доступ к SSH, HTTP, HTTPS и ноде. Запросит IPv4-адрес панели Remnawave. |
| **5** | Перезапуск ноды | **1** перезапустит контейнеры. **2** также загрузит свежие образы и откроет логи. |
| **6** | Расписание cron | **1** включит обновления по средам. **2** покажет задачи root. **3** добавит к обновлениям перезагрузку по вторникам. |
| **7** | Установка RemnaNode | Напомнит порт из UFW, откроет конфигурацию в nano и запустит ноду. |
| **8** | Логи | **1** настроит ротацию. **2** очистит логи ноды и их архивы. **3** обнулит другие текстовые логи в `/var/log`. |
| **9** | [Multitest](https://github.com/saveksme/multitest) | Установит команду `multitest` для диагностики сервера. |
| **10** | [tblocker](https://github.com/kutovoys/xray-torrent-blocker) | Запустит установщик блокировщика торрентов. |
| **11** | ICMP для IPv4 | Включит блокировку в стандартных цепочках INPUT и FORWARD в UFW. |
| **12** | BBR + CAKE | Изменит алгоритм управления перегрузкой TCP и очередь по умолчанию. |
| **13** | IPv6 | Отключит IPv6 и сохранит настройку после перезагрузки. |
| **A** | Автообновление | Включит или выключит ежедневное обновление maicontrol. |
| **14** | Обновление скрипта | Установит новую версию, если она доступна. |
| **15** | Удаление | Отключит таймер, удалит команду и закроет меню. |

## Настройка сервера

> [!IMPORTANT]
> Перед сменой порта SSH разрешите новый TCP-порт в панели хостинга. Оставьте текущую сессию открытой, пока не проверите вход во втором терминале. Перед отключением IPv6 подключитесь по IPv4 или через консоль хостинга.

<details>
<summary><strong>SSH и UFW · какие порты откроются</strong></summary>

**3** проверяет настройки через `sshd`, при активном UFW разрешает новый порт и после перезапуска проверяет, слушает ли его SSH. При сбое скрипт попытается восстановить прежнюю конфигурацию. При переносе с 22 общее разрешение `22/tcp` удаляется из активного UFW, только если новый порт работает, а старый свободен. Правила с ограничениями, комментариями и профилями сохраняются.

**4** открывает входящие TCP-порты SSH, 80 и 443, разрешает доступ к порту ноды с адреса панели и запрещает исходящие соединения на 25, 465 и 587. Порт текущей SSH-сессии тоже сохраняется, кроме 22 после подтверждённого переноса.

Проверьте старые разрешения командой `ufw status numbered`. Правила для прежних адресов панели остаются в UFW. [Порты, опубликованные Docker, могут обходить UFW](https://docs.docker.com/engine/install/ubuntu/#firewall-limitations).

</details>

<details>
<summary><strong>RemnaNode · конфигурация, tblocker и логи</strong></summary>

Подготовьте конфигурацию из панели Remnawave. Пункты **5** и **7** берут первый найденный файл в `/opt/remnanode` в порядке `compose.yaml`, `compose.yml`, `docker-compose.yml`, `docker-compose.yaml`. Для новой ноды создаётся `docker-compose.yml`. В nano сохраните файл через **Ctrl+O**, **Enter**, **Ctrl+X**. Для выхода из просмотра логов нажмите **Ctrl+C**.

После настройки UFW скрипт запоминает порт в `/var/lib/maicontrol/remnanode-port`. Если вы правили UFW вручную, сверьте подсказку с правилами. Для **10** включите журнал доступа Xray и сделайте его доступным на хосте. **Enter** принимает путь `/var/log/remnanode/access.log`. Установщики Docker и tblocker выполняются с правами root.

**8 → 1** настраивает logrotate с порогом 50 МБ и хранением до пяти архивов. Нажмите **Enter**, чтобы оставить логи. **8 → 2** запускает ротацию логов ноды и удаляет сжатые архивы. **8 → 3** обнуляет `*.log`, `syslog` и `messages` вне каталога ноды, пропуская ссылки, архивы и systemd journal.

</details>

<details>
<summary><strong>APT, cron и резервные копии</strong></summary>

Статус **2** основан на локальных списках APT. Если им больше суток, меню предупредит об этом. После выбора режима запускаются `apt-get update`, `dist-upgrade -y` и `autoremove -y`. При ошибке перезагрузка отменяется.

Время cron совпадает со временем сервера. Режимы **6 → 1** и **6 → 3** назначают обновления на среду в 03:00 и убирают старую ежедневную перезагрузку в 04:00. Режим **3** назначает перезагрузку на вторник в 03:15, режим **1** убирает её.

Копии изменяемых файлов SSH, Compose, logrotate, правил ICMP и непустого crontab хранятся в `/var/backups/maicontrol/`. Они могут содержать секреты.

</details>

<details>
<summary><strong>ICMP, BBR + CAKE и возврат IPv6</strong></summary>

**11** меняет правила IPv4 в `/etc/ufw/before.rules`. Блокировка служебных сообщений ICMP может помешать [определению MTU пути](https://www.rfc-editor.org/rfc/rfc1191). **12** требует поддержки BBR и CAKE в ядре. Прежние значения записываются в комментарии в `/etc/sysctl.d/99-zz-maicontrol-bbr-cake.conf`.

**13** отключает IPv6 на интерфейсах. Служба systemd повторяет настройку при загрузке. Чтобы вернуть управление IPv6 системе, выполните эти команды от root и перезагрузите сервер в удобное время.

```bash
systemctl disable maicontrol-ipv6.service
rm -f /etc/systemd/system/maicontrol-ipv6.service /etc/sysctl.d/99-zz-maicontrol-ipv6.conf
systemctl daemon-reload
```

</details>

## Обновление и удаление

| Команда | Действие |
|---|---|
| `maicontrol --version` | Показать установленную версию |
| `maicontrol update` | Установить более новую версию из [main](https://github.com/mai-water/maicontrol/tree/main) |
| `maicontrol uninstall` | Удалить команду и таймер обновления |

**Автообновление выключено по умолчанию.** Клавиша **A** переключает таймер systemd. Он запускает `maicontrol update` от root ежедневно после полуночи с задержкой до 30 минут. Если меню было открыто, выберите **14** и нажмите **Enter**, чтобы перейти на новую версию.

После удаления остаются настройки сервера, нода, пакеты, задачи cron, резервные копии и скачанный файл `maicontrol.sh`.

<details>
<summary><strong>Журнал автообновления и локальные тесты</strong></summary>

```bash
systemctl list-timers maicontrol-update.timer
journalctl -u maicontrol-update.service -n 20 --no-pager
```

Для проверки из корня репозитория запустите

```bash
bash -n maicontrol.sh
bash tests/test.sh
```

Тесты используют временные файлы и подменяют системные команды. GitHub Actions дополнительно запускает ShellCheck и проверяет установку и удаление на Ubuntu.

</details>

## Обратная связь

Я открыт к критике и предложениям в [Issues](https://github.com/mai-water/maicontrol/issues). Перед отправкой уберите из логов и скриншотов пароли, токены и адреса серверов. Если maicontrol пригодился, буду рад ⭐ на GitHub.

Автор — [mai](https://github.com/mai-water) · В разработке, тестах и документации помог [Codex](https://openai.com/codex/)
