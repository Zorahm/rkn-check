#!/usr/bin/env bash
set -u

# URL сырого репозитория GitHub
REPO_RAW="${RKN_CHECK_REPO:-https://raw.githubusercontent.com/Zorahm/rkn-check/main}"

# --- Цвета и оформление ---
if [[ -t 1 ]]; then
  BOLD=$'\033[1m'
  DIM=$'\033[2m'
  RED=$'\033[31m'
  GREEN=$'\033[32m'
  YELLOW=$'\033[33m'
  CYAN=$'\033[36m'
  RESET=$'\033[0m'
  IS_TTY=1
else
  BOLD=""; DIM=""; RED=""; GREEN=""; YELLOW=""; CYAN=""; RESET=""
  IS_TTY=0
fi

# Стандартный Braille-спиннер
SPINNER_FRAMES=( '⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏' )

run_with_spinner() {
  local label="$1"
  shift
  local out_file
  out_file=$(mktemp)

  "$@" >"$out_file" 2>/dev/null &
  local pid=$!
  local i=0

  if [[ $IS_TTY -eq 1 ]]; then
    tput civis 2>/dev/null || true
    while kill -0 "$pid" 2>/dev/null; do
      printf "\r  ${CYAN}%s${RESET} %s" "${SPINNER_FRAMES[$i]}" "$label"
      i=$(( (i + 1) % ${#SPINNER_FRAMES[@]} ))
      sleep 0.08
    done
    printf "\r\033[K"
    tput cnorm 2>/dev/null || true
  fi

  wait "$pid"
  local rc=$?
  LAST_OUT=$(cat "$out_file")
  rm -f "$out_file"
  return $rc
}

format_bytes() {
  local b="${1:-0}"
  awk -v b="$b" 'BEGIN {
    if (b >= 1048576) printf "%.2f MB", b / 1048576;
    else if (b >= 1024) printf "%.1f KB", b / 1024;
    else printf "%d B", b;
  }'
}

print_box_top() {
  local title="$1"
  local subtitle="${2:-}"
  local total_w=70
  local left="╭─ ${title} "
  local right=""
  [[ -n "$subtitle" ]] && right=" ${subtitle} ─╮" || right="╮"
  local used=$(( ${#left} + ${#right} ))
  local fill=$(( total_w - used ))
  (( fill < 1 )) && fill=1
  local line
  line=$(printf '─%.0s' $(seq 1 "$fill"))
  printf "${DIM}╭─${RESET} ${BOLD}${CYAN}%s${RESET} ${DIM}%s%s${RESET}\n" "$title" "$line" "$right"
}

print_box_bottom() {
  local line
  line=$(printf '─%.0s' $(seq 1 70))
  printf "${DIM}╰%s╯${RESET}\n" "$line"
}

print_section() {
  local title="$1"
  local line
  line=$(printf '─%.0s' $(seq 1 70))
  printf "  ${BOLD}%s${RESET}\n" "$title"
  printf "  ${DIM}%s${RESET}\n" "$line"
}

# --- Права и автоустановка пакетов ---
SUDO=""
if [[ "${EUID:-$(id -u)}" -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi

install_packages() {
  local pkgs=("$@")
  [[ ${#pkgs[@]} -eq 0 ]] && return 0

  if command -v apt-get >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." \
      bash -c "$SUDO apt-get update -qq && $SUDO DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ${pkgs[*]}"
  elif command -v dnf >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." $SUDO dnf install -y -q "${pkgs[@]}"
  elif command -v yum >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." $SUDO yum install -y -q "${pkgs[@]}"
  elif command -v apk >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." $SUDO apk add --no-cache -q "${pkgs[@]}"
  elif command -v pacman >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." $SUDO pacman -Sy --noconfirm --needed "${pkgs[@]}"
  elif command -v brew >/dev/null 2>&1; then
    run_with_spinner "Ставлю пакеты (${pkgs[*]})..." brew install "${pkgs[@]}"
  else
    return 1
  fi
}

ensure_deps() {
  local mode="$1"
  local missing_pkgs=()

  if ! command -v curl >/dev/null 2>&1; then
    missing_pkgs+=("curl")
  fi

  if [[ "$mode" == "server" ]]; then
    if ! command -v python3 >/dev/null 2>&1; then
      missing_pkgs+=("python3")
    fi
  else
    if ! command -v whois >/dev/null 2>&1 && ! command -v dig >/dev/null 2>&1; then
      missing_pkgs+=("whois")
    fi
  fi

  if [[ ${#missing_pkgs[@]} -gt 0 ]]; then
    if ! install_packages "${missing_pkgs[@]}"; then
      echo "  ${YELLOW}⚠ Не удалось автоматически поставить: ${missing_pkgs[*]}${RESET}"
    fi
  fi

  if [[ "$mode" == "server" ]] && ! command -v python3 >/dev/null 2>&1; then
    echo "  ${RED}✖ Ошибка: нужен python3 для режима server.${RESET}"
    exit 1
  fi
  if [[ "$mode" == "check" ]] && ! command -v curl >/dev/null 2>&1; then
    echo "  ${RED}✖ Ошибка: нужен curl для проверки.${RESET}"
    exit 1
  fi
}

# --- Справка ---
usage() {
  echo ""
  print_box_top "rkn_check.sh" "Проверка доступности и ТСПУ"
  echo "${DIM}│${RESET}  Проверка IP-блокировки, TLS/SNI и «заморозки» 16 КБ (ТСПУ)"
  print_box_bottom
  echo ""
  echo "  ${BOLD}Команды:${RESET}"
  echo "    ${CYAN}rkn_check.sh server [порт]${RESET}"
  echo "        ${DIM}Поднять на проверяемом VPS временный маяк (1 МБ файл).${RESET}"
  echo "        ${DIM}Сам поставит python3, временно откроет порт в UFW и закроет при Ctrl+C.${RESET}"
  echo ""
  echo "    ${CYAN}rkn_check.sh <цель> [--sni <домен>]${RESET}"
  echo "        ${DIM}Проверить цель с текущей машины (IP, IP:порт, домен или URL).${RESET}"
  echo ""
  echo "    ${CYAN}rkn_check.sh from <user@сервер> <цель> [--sni <домен>]${RESET}"
  echo "        ${DIM}Проверить <цель> удалённо с другого сервера по SSH (без копирования скрипта).${RESET}"
  echo ""
  echo "  ${BOLD}Запуск напрямую с GitHub (без скачивания):${RESET}"
  echo "    ${DIM}Linux / macOS:${RESET}  curl -sSL ${REPO_RAW}/rkn_check.sh | bash -s -- 1.2.3.4"
  echo "    ${DIM}Windows (PS):${RESET}   & ([scriptblock]::Create((irm ${REPO_RAW}/rkn_check.ps1))) 1.2.3.4"
  echo ""
}

if [[ $# -lt 1 || "$1" == "-h" || "$1" == "--help" ]]; then
  usage
  exit 0
fi

# --- Режим 1: Удалённый запуск с другого сервера по SSH ---
if [[ "$1" == "from" ]]; then
  if [[ $# -lt 3 ]]; then
    echo "${RED}✖ Укажи откуда и что проверять:${RESET} rkn_check.sh from <user@ru-server> <цель>"
    exit 1
  fi
  SSH_HOST="$2"
  shift 2
  if [[ -f "$0" && "$0" != "bash" && "$0" != "-bash" ]]; then
    B64_SCRIPT=$(base64 < "$0" | tr -d '\n')
  else
    B64_SCRIPT=$(curl -fsSL "${REPO_RAW}/rkn_check.sh" | base64 | tr -d '\n')
  fi
  if [[ -z "$B64_SCRIPT" ]]; then
    echo "${RED}✖ Не удалось получить скрипт для отправки по SSH.${RESET}"
    exit 1
  fi
  REMOTE_ARGS=""
  for arg in "$@"; do
    REMOTE_ARGS+=" $(printf '%q' "$arg")"
  done
  echo ""
  echo "  ${CYAN}→${RESET} ${BOLD}Запускаю проверку с ${CYAN}${SSH_HOST}${RESET}${BOLD}...${RESET}"
  ssh -t "$SSH_HOST" "tmp=\$(mktemp); printf '%s' '${B64_SCRIPT}' | base64 -d > \"\$tmp\"; bash \"\$tmp\" ${REMOTE_ARGS}; rc=\$?; rm -f \"\$tmp\"; exit \$rc"
  exit $?
fi

# --- Режим 2: Тестовый сервер (маяк) на проверяемом VPS ---
if [[ "$1" == "server" || "$1" == "--serve" ]]; then
  PORT="${2:-8080}"
  ensure_deps "server"

  SRV_DIR=$(mktemp -d)
  UFW_OPENED=0
  CLEANED=0

  cleanup_server() {
    [[ $CLEANED -eq 1 ]] && return
    CLEANED=1
    tput cnorm 2>/dev/null || true
    rm -rf "$SRV_DIR"
    if [[ $UFW_OPENED -eq 1 ]]; then
      echo ""
      if $SUDO ufw delete allow "${PORT}/tcp" >/dev/null 2>&1; then
        echo "  ${GREEN}✔ UFW:${RESET} временное правило для порта ${PORT}/tcp закрыто."
      else
        echo "  ${YELLOW}⚠ UFW:${RESET} не удалось автоматически удалить правило для ${PORT}/tcp — проверь 'ufw status'."
      fi
    fi
    echo "  ${DIM}Маяк остановлен, временные файлы удалены.${RESET}"
  }
  trap cleanup_server EXIT INT TERM

  run_with_spinner "Генерирую несжимаемые тестовые файлы (1 МБ и 2 КБ)..." \
    bash -c "head -c 1048576 /dev/urandom > '$SRV_DIR/big.bin' && head -c 2048 /dev/urandom > '$SRV_DIR/small.bin'"

  UFW_NOTE="не активен"
  if command -v ufw >/dev/null 2>&1; then
    if $SUDO ufw status 2>/dev/null | grep -qi "status: active"; then
      if ! $SUDO ufw status 2>/dev/null | grep -Eq "^${PORT}(/tcp)?[[:space:]]+ALLOW"; then
        if $SUDO ufw allow "${PORT}/tcp" comment "rkn-check-tmp" >/dev/null 2>&1; then
          UFW_OPENED=1
          UFW_NOTE="временно открыт"
        else
          UFW_NOTE="не удалось открыть автоматически"
        fi
      else
        UFW_NOTE="уже открыт"
      fi
    fi
  fi

  PUB_IP=$(curl -4 -s --max-time 3 https://api.ipify.org 2>/dev/null || curl -4 -s --max-time 3 https://ifconfig.me 2>/dev/null || echo "<IP_СЕРВЕРА>")

  if [[ "$PORT" == "8080" ]]; then
    TARGET_ARG="${PUB_IP}"
  else
    TARGET_ARG="${PUB_IP}:${PORT}"
  fi

  echo ""
  print_box_top "rkn_check · Маяк"
  printf "${DIM}│${RESET}  ${BOLD}Порт  ${RESET}  %s/tcp  ${DIM}(UFW: %s)${RESET}\n" "$PORT" "$UFW_NOTE"
  printf "${DIM}│${RESET}  ${BOLD}Статус${RESET}  ${GREEN}работает${RESET}  ${DIM}(Ctrl+C для остановки и закрытия порта)${RESET}\n"
  print_box_bottom
  echo ""
  echo "  ${BOLD}Проверяй с РФ (без VPN):${RESET}"
  echo ""
  echo "  ${DIM}Linux / macOS:${RESET}"
  echo "  ${GREEN}curl -sSL ${REPO_RAW}/rkn_check.sh | bash -s -- ${TARGET_ARG}${RESET}"
  echo ""
  echo "  ${DIM}Windows (PowerShell):${RESET}"
  echo "  ${GREEN}& ([scriptblock]::Create((irm ${REPO_RAW}/rkn_check.ps1))) ${TARGET_ARG}${RESET}"
  echo ""
  echo "  ${DIM}Через SSH-хост:${RESET}"
  echo "  ${GREEN}curl -sSL ${REPO_RAW}/rkn_check.sh | bash -s -- from root@ru-vps ${TARGET_ARG}${RESET}"
  echo ""

  python3 -m http.server "$PORT" --directory "$SRV_DIR"
  exit 0
fi

# --- Режим 3: Проверка цели ---
[[ "$1" == "check" ]] && shift
if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

TARGET="$1"
shift
CUSTOM_SNI=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sni) CUSTOM_SNI="${2:-}"; shift 2 ;;
    *) CUSTOM_SNI="$1"; shift ;;
  esac
done

ensure_deps "check"

# Умный разбор цели
if [[ "$TARGET" =~ ^https?:// ]]; then
  URL="$TARGET"
elif [[ "$TARGET" == *:* ]]; then
  REST_PART="${TARGET#*:}"
  if [[ "$REST_PART" == */* ]]; then
    URL="http://$TARGET"
  elif [[ "$REST_PART" == "443" ]]; then
    URL="https://$TARGET/"
  else
    URL="http://$TARGET/big.bin"
  fi
elif [[ "$TARGET" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  # Если передан голый IP — проверяем, поднят ли маяк на 8080
  if run_with_spinner "Ищу маяк на ${TARGET}:8080..." \
      curl -s --connect-timeout 2 --max-time 3 -I "http://${TARGET}:8080/big.bin"; then
    if grep -qi "^HTTP/.* 200" <<< "$LAST_OUT"; then
      URL="http://${TARGET}:8080/big.bin"
    else
      URL="https://${TARGET}/"
    fi
  else
    URL="https://${TARGET}/"
  fi
else
  URL="https://${TARGET}/"
fi

SCHEME="${URL%%://*}"
REST="${URL#*://}"
HOSTPORT="${REST%%/*}"
HOST="${HOSTPORT%%:*}"
if [[ "$HOSTPORT" == *:* ]]; then
  PORT="${HOSTPORT##*:}"
else
  [[ "$SCHEME" == "https" ]] && PORT=443 || PORT=80
fi

TMP_FILE=$(mktemp)
trap 'tput cnorm 2>/dev/null || true; rm -f "$TMP_FILE"' EXIT INT TERM

# Определение IP и AS
IP=""
if [[ "$HOST" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  IP="$HOST"
elif command -v getent >/dev/null 2>&1; then
  IP=$(getent ahostsv4 "$HOST" 2>/dev/null | awk 'NR==1{print $1}')
elif command -v dig >/dev/null 2>&1; then
  IP=$(dig +short A "$HOST" | head -n1)
fi

ASN_INFO=""
if [[ -n "$IP" ]]; then
  if command -v whois >/dev/null 2>&1; then
    run_with_spinner "Определяю AS для $IP..." whois -h whois.cymru.com " -v $IP"
    ASN_INFO=$(printf '%s\n' "$LAST_OUT" | tail -n1 | sed 's/^[[:space:]]*//')
  elif command -v dig >/dev/null 2>&1; then
    REV_IP=$(awk -F. '{print $4"."$3"."$2"."$1}' <<< "$IP")
    run_with_spinner "Определяю AS для $IP..." dig +short "${REV_IP}.origin.asn.cymru.com" TXT
    ASN_INFO=$(printf '%s\n' "$LAST_OUT" | head -n1 | tr -d '"')
  fi
fi

echo ""
print_box_top "rkn_check" "Проверка доступности и ТСПУ"
printf "${DIM}│${RESET}  ${BOLD}%-6s${RESET} ${CYAN}%s${RESET}\n" "Цель" "$URL"
[[ -n "$CUSTOM_SNI" ]] && printf "${DIM}│${RESET}  ${BOLD}%-6s${RESET} %s\n" "SNI" "$CUSTOM_SNI"
[[ -n "$IP" ]]         && printf "${DIM}│${RESET}  ${BOLD}%-6s${RESET} %s\n" "IP" "$IP"
[[ -n "$ASN_INFO" ]]   && printf "${DIM}│${RESET}  ${BOLD}%-6s${RESET} ${DIM}%s${RESET}\n" "AS" "$ASN_INFO"
print_box_bottom
echo ""

CURL_EXTRA=()
REQ_URL="$URL"
if [[ -n "$CUSTOM_SNI" && -n "$IP" ]]; then
  CURL_EXTRA=(--resolve "${CUSTOM_SNI}:${PORT}:${IP}")
  if [[ "$REST" == */* ]]; then
    REQ_URL="${SCHEME}://${CUSTOM_SNI}:${PORT}/${REST#*/}"
  else
    REQ_URL="${SCHEME}://${CUSTOM_SNI}:${PORT}/"
  fi
fi

tcp_ok=0
tls_ok=0
freeze_hits=0
ok_hits=0
max_bytes=0

print_section "Тест 1/2 · Скачивание (3 прогона, таймаут 12с)"
for i in 1 2 3; do
  : > "$TMP_FILE"
  run_with_spinner "Прогон $i из 3..." \
    curl -k -s -L --connect-timeout 5 --max-time 12 \
      "${CURL_EXTRA[@]}" \
      -o "$TMP_FILE" \
      -w '%{http_code} %{time_connect} %{time_appconnect}' \
      "$REQ_URL"
  RC=$?
  BYTES=$(wc -c < "$TMP_FILE" | tr -d ' ')
  HUMAN_BYTES=$(format_bytes "$BYTES")
  read -r CODE T_CONN T_TLS <<< "${LAST_OUT:-000 0 0}"

  awk -v t="${T_CONN:-0}" 'BEGIN{exit !(t+0 > 0)}' && ((tcp_ok++))
  if [[ "$SCHEME" == "https" ]]; then
    awk -v t="${T_TLS:-0}" 'BEGIN{exit !(t+0 > 0)}' && ((tls_ok++))
  else
    ((tls_ok++))
  fi

  (( BYTES > max_bytes )) && max_bytes=$BYTES

  if [[ $RC -eq 28 && $BYTES -ge 1024 && $BYTES -le 65536 ]]; then
    ((freeze_hits++))
    STATUS_PLAIN="⚠ FREEZE ~$((BYTES/1024)) KB"
    STATUS_COLOR="$YELLOW"
  elif [[ $RC -eq 0 ]]; then
    ((ok_hits++))
    STATUS_PLAIN="✔ OK"
    STATUS_COLOR="$GREEN"
  else
    STATUS_PLAIN="✖ FAIL (curl=$RC)"
    STATUS_COLOR="$RED"
  fi

  PADDED_STATUS=$(printf "%-18s" "$STATUS_PLAIN")
  if [[ "$SCHEME" == "https" ]]; then
    printf "  ${DIM}#%d${RESET}  ${STATUS_COLOR}%s${RESET}  ${DIM}HTTP${RESET} %-3s  %-9s  ${DIM}tcp${RESET} %ss  ${DIM}tls${RESET} %ss\n" \
      "$i" "$PADDED_STATUS" "$CODE" "$HUMAN_BYTES" "$T_CONN" "$T_TLS"
  else
    printf "  ${DIM}#%d${RESET}  ${STATUS_COLOR}%s${RESET}  ${DIM}HTTP${RESET} %-3s  %-9s  ${DIM}tcp${RESET} %ss\n" \
      "$i" "$PADDED_STATUS" "$CODE" "$HUMAN_BYTES" "$T_CONN"
  fi
done

echo ""
print_section "Тест 2/2 · Короткие запросы (Range: 0-2047)"
short_ok=0
dots=""
for i in 1 2 3; do
  if run_with_spinner "Короткий запрос $i из 3..." \
      curl -k -s --connect-timeout 4 --max-time 5 "${CURL_EXTRA[@]}" \
        -H "Range: bytes=0-2047" -o /dev/null "$REQ_URL"; then
    ((short_ok++))
    dots+="${GREEN}●${RESET} "
  else
    dots+="${RED}○${RESET} "
  fi
done
echo "  Прошло:  ${dots} ${BOLD}(${short_ok} / 3)${RESET}"

echo ""
print_box_top "Вердикт"
if [[ $tcp_ok -eq 0 ]]; then
  echo "${DIM}│${RESET}  ${RED}${BOLD}[IP / PORT BLOCK]${RESET}"
  echo "${DIM}│${RESET}  TCP-рукопожатие не проходит. Вероятна блокировка IP/порта или закрыт порт."
elif [[ "$SCHEME" == "https" && $tls_ok -eq 0 ]]; then
  echo "${DIM}│${RESET}  ${RED}${BOLD}[TLS / SNI BLOCK]${RESET}"
  echo "${DIM}│${RESET}  TCP открывается, но соединение рвётся/виснет на TLS-рукопожатии (блок SNI/DPI)."
elif [[ $freeze_hits -ge 2 ]]; then
  echo "${DIM}│${RESET}  ${YELLOW}${BOLD}[TCP FREEZE 16 KB]${RESET}"
  echo "${DIM}│${RESET}  Соединение открывается, но стабильно встаёт на ~4–40 КБ."
  echo "${DIM}│${RESET}  Похоже на заморозку AS/подсети со стороны ТСПУ."
elif [[ $ok_hits -ge 2 ]]; then
  if [[ $max_bytes -lt 65536 ]]; then
    echo "${DIM}│${RESET}  ${YELLOW}${BOLD}[МАЛО ДАННЫХ]${RESET}"
    echo "${DIM}│${RESET}  Ответ меньше 64 КБ ($(format_bytes "$max_bytes")) — заморозку 16 КБ не поймать."
    echo "${DIM}│${RESET}  ${DIM}Подсказка: запусти '$0 server' на проверяемом VPS и повтори тест.${RESET}"
  else
    echo "${DIM}│${RESET}  ${GREEN}${BOLD}[OK]${RESET}"
    echo "${DIM}│${RESET}  Скачалось целиком ($(format_bytes "$max_bytes")). Блокировки IP и заморозки 16 КБ нет."
  fi
else
  echo "${DIM}│${RESET}  ${YELLOW}${BOLD}[НЕОДНОЗНАЧНО]${RESET}"
  echo "${DIM}│${RESET}  Есть обрывы без чёткого паттерна 16 КБ. Повтори с другого провайдера."
fi
print_box_bottom
echo ""
