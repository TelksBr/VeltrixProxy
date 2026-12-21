#!/bin/bash
set -euo pipefail

RED="${RED:-\033[0;31m}"
GREEN="${GREEN:-\033[0;32m}"
YELLOW="${YELLOW:-\033[1;33m}"
BLUE="${BLUE:-\033[0;34m}"
CYAN="${CYAN:-\033[0;36m}"
NC="${NC:-\033[0m}"

REPO="TelksBr/VeltrixProxy"
PROJECT_NAME="VTProxy"
INSTALL_URL="https://raw.githubusercontent.com/TelksBr/VeltrixProxy/main/install.sh"
RELEASE_BINARY_PREFIX="proxy"
UDPGW_REPO="${UDPGW_REPO:-TelksBr/VeltrixUPGW}"
BINARY_NAME="proxy-server"
UDPGW_BINARY_NAME="udpgw"
MENU_NAME="vt"
INSTALL_DIR="/usr/local/bin"
INSTALLER_REV="48"
MENU_REV_FILE="/etc/vt-menu-revision"
DEFAULT_USER_AGENT="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"
VERSION_FILE="/etc/proxy-version"
UDPGW_VERSION_FILE="/etc/udpgw-version"
LEGACY_BINARY_NAME="proxy"
LEGACY_VERSION_FILE="/etc/proxyvt-version"
BOX_WIDTH=51
TMP_DIR=""
MENU_COMMIT_SHA=""
ACTIVE_PROXY_SERVICES=()
ACTIVE_UDPGW=false
ACTIVE_UDPGW_SERVICES=()
SERVICES_WERE_STOPPED=false
INSTALL_COMPLETED=false

MODE="install"
VERSION=""
UDPGW_VERSION=""
INSTALLED_UDPGW_VERSION=""
ASSUME_YES=false
BINARY_ONLY=false
SKIP_HEADER=false
MAX_VERSIONS=10
PROXY_TOKEN=""
INSTALL_IP=""
SKIP_UDPGW=true


STEP_TITLES=(
  "Privilégios de Root e Sudo"
  "Dependências (curl, checksum, install, iptables)"
  "Sincronização de Relógio do Sistema (NTP)"
  "Plataforma e Releases do GitHub"
  "Baixando e Instalando Binário do Proxy"
  "Otimizações de Kernel e BBR"
  "Instalando Menu CLI (vt)"
  "Sincronizando e Reiniciando Serviços Systemd"
)

STEP_STATUSES=(0 0 0 0 0 0 0 0)
STEP_SUBTITLES=("" "" "" "" "" "" "" "")

set_step_status() {
  local step_idx="$1"
  local status="$2"
  local sub="${3:-}"

  STEP_STATUSES[$step_idx]="$status"
  [[ -n "$sub" ]] && STEP_SUBTITLES[$step_idx]="$sub"

  render_step_dashboard
}

log_info() {
  if [[ "$SKIP_HEADER" == true ]]; then
    echo -e "${CYAN}👉 $1${NC}"
  fi
}

log_success() {
  if [[ "$SKIP_HEADER" == true ]]; then
    echo -e "${GREEN}✅ $1${NC}"
  fi
}

log_warn() {
  if [[ "$SKIP_HEADER" == true ]]; then
    echo -e "${YELLOW}⚠️  $1${NC}"
  else
    echo -e "${YELLOW}⚠️  $1${NC}" >&2
  fi
}

log_error() {
  echo -e "${RED}❌ $1${NC}" >&2
}

has_command() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 && return 0
  [[ -x "/usr/bin/$cmd" ]] && return 0
  [[ -x "/bin/$cmd" ]] && return 0
  return 1
}

has_checksum_command() {
  has_command sha256sum || has_command gsha256sum || has_command shasum
}

run_checksum_verify() {
  local sha_file="$1"
  if has_command sha256sum; then
    sha256sum -c "$sha_file"
  elif has_command gsha256sum; then
    gsha256sum -c "$sha_file"
  elif has_command shasum; then
    shasum -a 256 -c "$sha_file"
  else
    log_warn "Comando de checksum indisponível. Pulando verificação..."
    return 0
  fi
}

usage() {
  cat <<EOF
Uso: $0 [opções]

Modos:
  (padrão)        Instalação interativa (detecta e atualiza serviços existentes)
  --install       Mesmo que o padrão
  --update        Atualiza proxy (latest); migra UDPGW para motor interno
  --reinstall     Reinstala binários e menu vt (interativo ou com --latest)
  --uninstall     Remove e desinstala completamente o VTProxy e serviços

Opções:
  --latest, -L    Usa a versão mais recente do proxy (também atualiza o menu)
  --version TAG   Versão específica do proxy (ex: v2.1.0)
  --with-udpgw         (legado) Ignorado: BadVPN externo é removido; motor interno no proxy
  --udpgw-version TAG  (legado) Ignorado: não há update separado do VeltrixUPGW
  --no-udpgw           Padrão — BadVPN é interno no proxy (não instala udpgw externo)
  --binary-only   Instala/atualiza apenas os binários (não instala o menu vt)
  --proxy-token T Token da licença proxy (VT)
  --ip IP         IP da VPS vinculado à licença
  --yes, -y       Sem confirmações interativas
  --quiet, -q     Menos saída visual (não limpa a tela)
  -h, --help      Exibe esta ajuda

Exemplos:
  $0
  $0 --update --yes
  $0 --uninstall --yes
  $0 --reinstall --latest --yes
  $0 --version v2.1.0 --yes
  $0 -- --proxy-token 'VT-XXXX' --ip '1.2.3.4' --yes
EOF
}

cleanup() {
  [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"

  if [[ "$MODE" == "uninstall" ]]; then
    return 0
  fi

  if [[ "$SERVICES_WERE_STOPPED" == true && "$INSTALL_COMPLETED" != true ]]; then
    log_warn "Instalação interrompida — tentando restaurar serviços parados..."
    has_systemd && run_privileged systemctl daemon-reload 2>/dev/null || true
    restart_proxy_services || true
  fi
}
trap cleanup EXIT

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
    --install) MODE="install" ;;
    --update) MODE="update" ;;
    --reinstall) MODE="reinstall" ;;
    --uninstall | --remove) MODE="uninstall" ;;
    --latest | -L)
      VERSION="latest"
      ;;
    --version)
      shift
      VERSION="${1:-}"
      [[ -n "$VERSION" ]] || { log_error "Use --version TAG"; exit 1; }
      ;;
    --with-udpgw)
      log_warn "--with-udpgw ignorado: BadVPN agora é interno no proxy (legado removido no update)."
      SKIP_UDPGW=true
      ;;
    --udpgw-version)
      shift
      log_warn "--udpgw-version ignorado: não há update separado do VeltrixUPGW."
      SKIP_UDPGW=true
      ;;
    --no-udpgw) SKIP_UDPGW=true ;;
    --binary-only) BINARY_ONLY=true ;;
    --proxy-token)
      shift
      PROXY_TOKEN="${1:-}"
      [[ -n "$PROXY_TOKEN" ]] || { log_error "Use --proxy-token TOKEN"; exit 1; }
      ;;
    --ip)
      shift
      INSTALL_IP="${1:-}"
      [[ -n "$INSTALL_IP" ]] || { log_error "Use --ip IP"; exit 1; }
      ;;
    --yes | -y) ASSUME_YES=true ;;
    --quiet | -q) SKIP_HEADER=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    --)
      ;;
    *)
      log_error "Opção desconhecida: $1"
      usage
      exit 1
      ;;
    esac
    shift
  done

  case "$MODE" in
  update)
    [[ -z "$VERSION" ]] && VERSION="latest"
    [[ -z "$UDPGW_VERSION" ]] && UDPGW_VERSION="latest"
    ASSUME_YES=true
    ;;
  reinstall)
    BINARY_ONLY=false
    ;;
  esac
}

strip_ansi_text() {
  echo -e "$1" | sed -E 's/\x1B\[[0-9;]*[a-zA-Z]//g'
}

print_dash_rule() {
  local fill
  fill=$(printf '%*s' 59 "" | tr ' ' '-')
  echo -e "${BLUE:-\033[0;34m}+${fill}+${NC:-\033[0m}"
}

print_dashboard_center() {
  local text="$1"
  local color="${2:-$NC}"
  local inner_width=59
  local plain
  plain=$(strip_ansi_text "$text")
  local len=${#plain}
  local left=$(( (inner_width - len) / 2 ))
  local right=$((inner_width - len - left))
  ((left < 0)) && left=0
  ((right < 0)) && right=0

  printf "%b%*s%b%s%b%*s%b\n" "${BLUE:-\033[0;34m}|${NC:-\033[0m}" "$left" "" "$color" "$plain" "${NC:-\033[0m}" "$right" "" "${BLUE:-\033[0;34m}|${NC:-\033[0m}"
}

print_dashboard_item() {
  local tag="$1"
  local text="$2"
  local inner_width=59

  local plain_tag
  plain_tag=$(strip_ansi_text "$tag")
  local plain_text
  plain_text=$(strip_ansi_text "$text")

  local tag_len=${#plain_tag}
  local text_len=${#plain_text}
  local used_len=$((2 + tag_len + 1 + text_len))

  if ((used_len > inner_width - 2)); then
    local max_len=$((inner_width - 2 - 2 - tag_len - 1 - 3))
    text="${text:0:$max_len}..."
    plain_text=$(strip_ansi_text "$text")
    text_len=${#plain_text}
    used_len=$((2 + tag_len + 1 + text_len))
  fi

  local right_pad=$((inner_width - used_len))
  ((right_pad < 0)) && right_pad=0

  printf "%b  %b %s%*s%b\n" "${BLUE:-\033[0;34m}|${NC:-\033[0m}" "$tag" "$text" "$right_pad" "" "${BLUE:-\033[0;34m}|${NC:-\033[0m}"
}

render_step_dashboard() {
  [[ "${SKIP_HEADER:-false}" == true ]] && return 0

  if [[ -t 1 ]]; then
    printf '\033[H'
  fi

  local title="INSTALADOR & ATUALIZADOR ${PROJECT_NAME:-VTProxy}"
  local sub="Repositório: ${REPO:-} | Modo: ${MODE:-install}"

  print_dash_rule
  print_dashboard_center "$title" "${CYAN:-\033[0;36m}"
  print_dashboard_center "$sub" "${BLUE:-\033[0;34m}"
  print_dash_rule

  for i in "${!STEP_TITLES[@]}"; do
    local st_title="${STEP_TITLES[$i]}"
    local st_status="${STEP_STATUSES[$i]}"
    local st_sub="${STEP_SUBTITLES[$i]}"
    local tag=""

    case "$st_status" in
    0) tag="${BLUE:-\033[0;34m}[  ]${NC:-\033[0m}" ;;
    1) tag="${YELLOW:-\033[1;33m}[➜ ]${NC:-\033[0m}" ;;
    2) tag="${GREEN:-\033[0;32m}[OK]${NC:-\033[0m}" ;;
    3) tag="${YELLOW:-\033[1;33m}[!!]${NC:-\033[0m}" ;;
    4) tag="${RED:-\033[0;31m}[X ]${NC:-\033[0m}" ;;
    esac

    local line_str="${st_title}"
    if [[ -n "$st_sub" ]]; then
      line_str="${st_title} (${st_sub})"
    fi

    print_dashboard_item "$tag" "$line_str"
  done

  print_dash_rule
  echo
}

print_header() {
  [[ "$SKIP_HEADER" == true ]] && return 0
  clear
  render_step_dashboard
}

run_privileged() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    log_error "Privilégios de root necessários. Execute como root ou instale sudo."
    exit 1
  fi
}

detect_package_manager() {
  if command -v apt-get >/dev/null 2>&1; then
    echo apt
  elif command -v apk >/dev/null 2>&1; then
    echo apk
  elif command -v dnf >/dev/null 2>&1; then
    echo dnf
  elif command -v yum >/dev/null 2>&1; then
    echo yum
  elif command -v pacman >/dev/null 2>&1; then
    echo pacman
  elif command -v zypper >/dev/null 2>&1; then
    echo zypper
  else
    echo unknown
  fi
}

get_missing_commands() {
  local missing=()
  has_command curl || missing+=("curl")
  has_checksum_command || missing+=("sha256sum")
  has_command install || missing+=("install")
  has_command iptables || missing+=("iptables")
  if [[ ${#missing[@]} -gt 0 ]]; then
    printf '%s\n' "${missing[@]}"
  fi
}

needs_sudo_install() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] && ! has_command sudo
}

ensure_sudo() {
  local pm

  needs_sudo_install || return 0

  pm=$(detect_package_manager)
  if [[ "$pm" == "unknown" ]]; then
    log_warn "sudo não encontrado e gerenciador de pacotes desconhecido — instale sudo manualmente."
    return 0
  fi

  log_info "sudo não encontrado — instalando via ${pm}..."
  if install_packages "$pm" sudo; then
    hash -r 2>/dev/null || true
    if has_command sudo; then
      log_success "sudo instalado."
    else
      log_warn "Pacote sudo instalado, mas comando ainda não disponível no PATH."
    fi
  else
    log_warn "Falha ao instalar sudo automaticamente."
  fi
}

commands_to_packages() {
  local pm="$1"
  shift
  local cmd packages=() pkg
  for cmd in "$@"; do
    cmd="${cmd//$'\r'/}"
    [[ -z "$cmd" ]] && continue
    case "$cmd" in
    curl) pkg="curl" ;;
    sha256sum | install) pkg="coreutils" ;;
    iptables) pkg="iptables" ;;
    *) continue ;;
    esac
    [[ " ${packages[*]} " == *" $pkg "* ]] || packages+=("$pkg")
  done
  if [[ ${#packages[@]} -gt 0 ]]; then
    printf '%s\n' "${packages[@]}"
  fi
}

install_packages() {
  local pm="$1"
  shift
  local packages=("$@")

  case "$pm" in
  apt)
    run_privileged apt-get update -qq
    # A package can be registered as installed while its executable is missing.
    # Reinstall it so APT restores files instead of reporting "already newest".
    run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y "${packages[@]}"
    ;;
  apk)
    run_privileged apk add --no-cache "${packages[@]}"
    ;;
  dnf)
    run_privileged dnf install -y "${packages[@]}"
    ;;
  yum)
    run_privileged yum install -y "${packages[@]}"
    ;;
  pacman)
    run_privileged pacman -Sy --noconfirm "${packages[@]}"
    ;;
  zypper)
    run_privileged zypper install -y "${packages[@]}"
    ;;
  *)
    return 1
    ;;
  esac
}

read_nonempty_lines() {
  local -n _target=$1
  local line
  _target=()
  while IFS= read -r line; do
    line="${line//$'\r'/}"
    [[ -n "$line" ]] && _target+=("$line")
  done
}

ensure_dependencies() {
  local missing=() packages=() still_missing=() pm line

  export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"
  read_nonempty_lines missing < <(get_missing_commands)
  [[ ${#missing[@]} -eq 0 ]] && return 0

  log_warn "Dependências ausentes: ${missing[*]}"

  pm=$(detect_package_manager)
  if [[ "$pm" == "unknown" ]]; then
    log_error "Gerenciador de pacotes não suportado."
    log_info "Instale manualmente: curl coreutils iptables"
    exit 1
  fi

  read_nonempty_lines packages < <(commands_to_packages "$pm" "${missing[@]}")
  if [[ ${#packages[@]} -eq 0 ]]; then
    log_error "Não foi possível mapear pacotes para: ${missing[*]}"
    exit 1
  fi

  log_info "Instalando dependências via ${pm}: ${packages[*]}"

  if ! install_packages "$pm" "${packages[@]}"; then
    log_error "Falha ao instalar dependências automaticamente."
    exit 1
  fi

  hash -r 2>/dev/null || true

  read_nonempty_lines still_missing < <(get_missing_commands)

  if [[ ${#still_missing[@]} -gt 0 ]]; then
    log_error "Ainda faltam dependências após instalação: ${still_missing[*]}"
    for line in "${still_missing[@]}"; do
      case "$line" in
      curl) log_info "curl não encontrado em: $(command -v curl 2>/dev/null || echo 'não localizado')" ;;
      sha256sum | install) log_info "Tente: apt install coreutils (ou equivalente no seu distro)" ;;
      iptables) log_info "Tente: apt install iptables (ou equivalente no seu distro)" ;;
      esac
    done
    exit 1
  fi

  log_success "Dependências OK (curl + checksum + install + iptables)."
}

# License v2 rejects client_ts outside ±5 minutes of API time. Local timezone
# (e.g. America/Sao_Paulo) is fine — Unix timestamps are absolute. We only need
# the wall clock synchronized via NTP.
#
# Must not abort install/update on NTP/network glitches (set -euo pipefail).
ensure_system_clock() {
  local pm http_date local_epoch remote_epoch skew=0

  log_info "Sincronizando relógio do sistema (NTP) — necessário para validação de licença..."

  pm=$(detect_package_manager)

  if ! command -v chronyd >/dev/null 2>&1 && ! command -v chronyc >/dev/null 2>&1; then
    case "$pm" in
    apt)
      install_packages apt chrony 2>/dev/null || log_warn "Falha ao instalar chrony; tentando systemd-timesyncd."
      hash -r 2>/dev/null || true
      ;;
    apk)
      install_packages apk chrony 2>/dev/null || true
      ;;
    dnf | yum)
      install_packages "$pm" chrony 2>/dev/null || true
      ;;
    pacman)
      install_packages pacman chrony 2>/dev/null || true
      ;;
    zypper)
      install_packages zypper chrony 2>/dev/null || true
      ;;
    esac
  fi

  if command -v chronyd >/dev/null 2>&1 || systemctl list-unit-files chrony.service 2>/dev/null | grep -q chrony; then
    run_privileged systemctl enable chrony 2>/dev/null || run_privileged systemctl enable chronyd 2>/dev/null || true
    run_privileged systemctl restart chrony 2>/dev/null || run_privileged systemctl restart chronyd 2>/dev/null || true
    sleep 2
    if command -v chronyc >/dev/null 2>&1; then
      run_privileged chronyc -a makestep >/dev/null 2>&1 || true
      sleep 1
      run_privileged chronyc -a makestep >/dev/null 2>&1 || true
    fi
  elif has_systemd; then
    case "$pm" in
    apt)
      install_packages apt systemd-timesyncd 2>/dev/null || true
      ;;
    esac
    if command -v timedatectl >/dev/null 2>&1; then
      run_privileged timedatectl set-ntp true 2>/dev/null || true
    fi
    run_privileged systemctl enable --now systemd-timesyncd 2>/dev/null || true
    sleep 3
  else
    log_warn "Nenhum cliente NTP disponível (chrony/timesyncd). Ajuste o relógio manualmente se a licença falhar."
    return 0
  fi

  local_epoch=$(date -u +%s 2>/dev/null || echo 0)
  http_date=$(curl -sSI --max-time 8 https://www.cloudflare.com 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="date"{print $2; exit}' || true)
  if [[ -z "$http_date" ]]; then
    http_date=$(curl -sSI --max-time 8 https://www.google.com 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="date"{print $2; exit}' || true)
  fi

  remote_epoch=""
  if [[ -n "$http_date" ]]; then
    remote_epoch=$(date -u -d "$http_date" +%s 2>/dev/null || true)
  fi

  if [[ -n "${remote_epoch}" && "$local_epoch" =~ ^[0-9]+$ && "$remote_epoch" =~ ^[0-9]+$ ]]; then
    skew=$((local_epoch - remote_epoch))
    if ((skew < 0)); then
      skew=$((-skew))
    fi
    if ((skew > 240)); then
      log_warn "Relógio ainda desalinhado (~${skew}s vs HTTP Date). Tentando makestep novamente..."
      if command -v chronyc >/dev/null 2>&1; then
        run_privileged chronyc -a makestep >/dev/null 2>&1 || true
        sleep 1
        local_epoch=$(date -u +%s 2>/dev/null || echo 0)
        skew=$((local_epoch - remote_epoch))
        if ((skew < 0)); then
          skew=$((-skew))
        fi
      fi
    fi
    if ((skew > 240)); then
      log_warn "Offset ~${skew}s (>4min). A API de licença exige ±5min — corrija NTP/firewall UDP 123."
      log_info "Hora local UTC: $(date -u '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true) | HTTP Date: ${http_date}"
    else
      log_success "Relógio sincronizado (offset ~${skew}s). Fuso local pode permanecer (ex.: America/Sao_Paulo)."
      log_info "UTC agora: $(date -u '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
    fi
  else
    if command -v chronyc >/dev/null 2>&1; then
      log_success "Chrony ativo (não foi possível cruzar com HTTP Date)."
    else
      log_warn "Não foi possível validar o horário via HTTP Date; confira com: date -u && chronyc tracking"
    fi
    log_info "UTC agora: $(date -u '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
  fi

  return 0
}

detect_platform() {
  case "$(uname -s)" in
  Linux*) OS_NAME=linux ;;
  *)
    log_error "Sistema operacional não suportado."
    exit 1
    ;;
  esac

  case "$(uname -m)" in
  x86_64) ARCH_NAME=amd64 ;;
  aarch64) ARCH_NAME=arm64 ;;
  armv7l) ARCH_NAME=arm ;;
  i386 | i686) ARCH_NAME=386 ;;
  *)
    log_error "Arquitetura não suportada: $(uname -m)"
    exit 1
    ;;
  esac

  log_info "Plataforma detectada: $OS_NAME/$ARCH_NAME"
}

detect_udpgw_arch() {
  case "$ARCH_NAME" in
  arm) echo "armv7" ;;
  *) echo "$ARCH_NAME" ;;
  esac
}

get_installed_version() {
  if [[ -x "${INSTALL_DIR}/${BINARY_NAME}" ]]; then
    "${INSTALL_DIR}/${BINARY_NAME}" --version 2>/dev/null | awk '{print $2}' | tr -d 'v' || true
    return
  fi

  if [[ -x "${INSTALL_DIR}/${LEGACY_BINARY_NAME}" ]]; then
    "${INSTALL_DIR}/${LEGACY_BINARY_NAME}" --version 2>/dev/null | awk '{print $2}' | tr -d 'v' || true
    return
  fi

  if [[ -f "$VERSION_FILE" ]]; then
    tr -d 'v' <"$VERSION_FILE"
    return
  fi

  if [[ -f "$LEGACY_VERSION_FILE" ]]; then
    tr -d 'v' <"$LEGACY_VERSION_FILE"
  fi
}

show_current_installation() {
  local current current_udpgw
  current=$(get_installed_version || true)
  current_udpgw=$(get_installed_udpgw_version || true)
  if [[ -n "$current" ]]; then
    log_info "Versão proxy instalada: v${current}"
    if [[ -x "${INSTALL_DIR}/${LEGACY_BINARY_NAME}" && ! -x "${INSTALL_DIR}/${BINARY_NAME}" ]]; then
      log_warn "Instalação legada detectada em ${INSTALL_DIR}/${LEGACY_BINARY_NAME}"
    fi
  else
    log_warn "Nenhuma instalação proxy detectada em ${INSTALL_DIR}/${BINARY_NAME}"
  fi

  if [[ -n "$current_udpgw" ]]; then
    log_info "Binário udpgw legado detectado: v${current_udpgw} (será desativado; BadVPN agora é interno)"
  fi
}

get_installed_udpgw_version() {
  if [[ -x "${INSTALL_DIR}/${UDPGW_BINARY_NAME}" ]]; then
    "${INSTALL_DIR}/${UDPGW_BINARY_NAME}" -version 2>/dev/null | tr -d 'v\r\n' || true
    return
  fi

  if [[ -f "$UDPGW_VERSION_FILE" ]]; then
    tr -d 'v' <"$UDPGW_VERSION_FILE"
  fi
}

fetch_release_tags() {
  local repo="$1"
  local -n out_array=$2
  local releases_json line atom_output latest_tag

  out_array=()

  # Tentativa 1: API REST oficial do GitHub (com User-Agent moderno)
  releases_json=$(curl -fsSL -A "$DEFAULT_USER_AGENT" --connect-timeout 5 --max-time 10 \
    "https://api.github.com/repos/${repo}/releases?per_page=${MAX_VERSIONS}" 2>/dev/null || true)

  if [[ -n "$releases_json" && "$releases_json" == \[* ]]; then
    while IFS= read -r line; do
      line="${line//$'\r'/}"
      [[ -n "$line" ]] && out_array+=("$line")
    done < <(
      echo "$releases_json" \
        | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' \
        | sed -E 's/.*"([^"]+)"$/\1/' \
        | grep -v 'menu-' \
        | head -n "$MAX_VERSIONS"
    )
  fi

  # Tentativa 2 (Contingência para erro 403 / rate limit da API): Feed Atom oficial (sem limite de taxa)
  if [[ ${#out_array[@]} -eq 0 ]]; then
    log_warn "API do GitHub indisponível ou limite de taxa atingido (403) para ${repo}; usando feed Atom..."
    atom_output=$(curl -fsSL -A "$DEFAULT_USER_AGENT" --connect-timeout 6 --max-time 12 \
      "https://github.com/${repo}/releases.atom" 2>/dev/null || true)

    if [[ -n "$atom_output" ]]; then
      while IFS= read -r line; do
        line="${line//$'\r'/}"
        [[ -n "$line" ]] && out_array+=("$line")
      done < <(
        echo "$atom_output" \
          | grep -oE '/releases/tag/[^"'\''<> ]+' \
          | sed 's|/releases/tag/||' \
          | grep -v 'menu-' \
          | sort -u -V -r \
          | head -n "$MAX_VERSIONS"
      )
    fi
  fi

  # Tentativa 3: Redirecionamento da release latest (/releases/latest -> 302 -> /tag/vX.Y.Z)
  if [[ ${#out_array[@]} -eq 0 ]]; then
    latest_tag=$(fetch_latest_release_tag "$repo" || true)
    if [[ -n "$latest_tag" ]]; then
      out_array+=("$latest_tag")
    fi
  fi

  # Se ainda vazio, só emite erro se não houver versão solicitada manualmente
  if [[ ${#out_array[@]} -eq 0 ]]; then
    if [[ "$repo" == "$REPO" && -n "$VERSION" && "$VERSION" != "latest" ]]; then
      out_array+=("$VERSION")
      log_warn "Não foi possível listar releases de ${repo}, mas prosseguindo com versão solicitada: ${VERSION}"
      return 0
    elif [[ "$repo" == "$UDPGW_REPO" && -n "$UDPGW_VERSION" && "$UDPGW_VERSION" != "latest" ]]; then
      out_array+=("$UDPGW_VERSION")
      log_warn "Não foi possível listar releases de ${repo}, mas prosseguindo com versão solicitada: ${UDPGW_VERSION}"
      return 0
    fi
    log_error "Nenhuma release encontrada em ${repo} (verifique conectividade ou limite de taxa do GitHub)."
    exit 1
  fi
}

fetch_releases() {
  fetch_release_tags "$REPO" RELEASES
}

fetch_udpgw_releases() {
  fetch_release_tags "$UDPGW_REPO" UDPGW_RELEASES
}

normalize_version_tag() {
  local value="$1"
  [[ -z "$value" || "$value" == "latest" ]] && return 1
  [[ "$value" == v* ]] || value="v${value}"
  echo "$value"
}

resolve_version_in_list() {
  local requested="$1"
  local -n available=$2
  local -n resolved=$3
  local label="$4"
  local repo="${5:-}"
  local tag normalized latest_tag

  if [[ "$requested" == "latest" || -z "$requested" ]]; then
    if [[ -n "$repo" ]]; then
      latest_tag=$(fetch_latest_release_tag "$repo" || true)
      if [[ -n "$latest_tag" ]]; then
        resolved="$latest_tag"
        log_success "Versão ${label} selecionada (releases/latest): ${resolved}"
        return 0
      fi
      log_warn "API releases/latest indisponível para ${repo}; usando lista recente."
    fi
    if [[ ${#available[@]} -gt 0 ]]; then
      resolved="${available[0]}"
      log_success "Versão ${label} selecionada (mais recente da lista): ${resolved}"
      return 0
    fi
  fi

  normalized=$(normalize_version_tag "$requested" || true)
  [[ -n "$normalized" ]] || normalized="$requested"

  for tag in "${available[@]}"; do
    if [[ "$tag" == "$normalized" ]]; then
      resolved="$tag"
      log_success "Versão ${label} selecionada: ${resolved}"
      return 0
    fi
  done

  # Se o usuário solicitou explicitamente uma versão, aceita mesmo que não esteja no array disponível
  if [[ -n "$normalized" && "$requested" != "latest" ]]; then
    resolved="$normalized"
    log_info "Usando versão solicitada ${label}: ${resolved}"
    return 0
  fi

  log_error "Versão ${label} ${requested} não encontrada nas últimas ${MAX_VERSIONS} releases."
  exit 1
}

prompt_version_selection() {
  local label="$1"
  local repo="$2"
  local -n available=$3
  local -n resolved=$4
  local choice

  echo ""
  echo -e "${BLUE}📦 Versões disponíveis (${label} — ${repo}):${NC}"
  for i in "${!available[@]}"; do
    printf " %d) %s\n" $((i + 1)) "${available[$i]}"
  done

  echo ""
  while true; do
    read -rp "Escolha a versão do ${label} [1]: " choice
    choice="${choice:-1}"
    if [[ "$choice" =~ ^[1-9][0-9]*$ ]] && ((choice >= 1 && choice <= ${#available[@]})); then
      resolved="${available[$((choice - 1))]}"
      log_success "Versão ${label} selecionada: ${resolved}"
      break
    fi
    log_error "Escolha inválida. Tente novamente."
  done
}

show_versions_and_select() {
  if [[ -n "$VERSION" ]]; then
    resolve_version_in_list "$VERSION" RELEASES VERSION "proxy" "$REPO"
  elif [[ "$ASSUME_YES" == true ]]; then
    resolve_version_in_list "latest" RELEASES VERSION "proxy" "$REPO"
  else
    prompt_version_selection "proxy" "$REPO" RELEASES VERSION
  fi

  # UDPGW externo não é mais instalado — motor interno no proxy
  UDPGW_VERSION=""
  SKIP_UDPGW=true
}

confirm_installation() {
  [[ "$ASSUME_YES" == true ]] && return 0

  echo ""
  local confirm_msg="Continuar com proxy ${VERSION} (UDPGW interno)?"
  read -rp "${confirm_msg} (s/N): " answer
  case "${answer,,}" in
  s | sim) ;;
  *)
    log_warn "Operação cancelada."
    exit 0
    ;;
  esac
}

download_file() {
  local url="$1"
  local output="$2"
  local http_status=""
  local mirror_url=""
  local mirrors=()

  # Tentativa 1: Download direto padrão (com User-Agent moderno)
  http_status=$(
    curl -fsSL \
      -A "$DEFAULT_USER_AGENT" \
      --retry 2 \
      --retry-delay 1 \
      --connect-timeout 10 \
      -H "Cache-Control: no-cache" \
      -H "Pragma: no-cache" \
      -w "%{http_code}" \
      -o "$output" \
      "$url" 2>/dev/null || true
  )

  # Tentativa 2: Forçar IPv4 se deu erro ou 403 (resolve bloqueio em blocos IPv6 da VPS na CDN)
  if [[ "$http_status" != "200" || ! -s "$output" ]]; then
    rm -f "$output" 2>/dev/null || true
    http_status=$(
      curl -4 -fsSL \
        -A "$DEFAULT_USER_AGENT" \
        --retry 2 \
        --retry-delay 1 \
        --connect-timeout 10 \
        -H "Cache-Control: no-cache" \
        -H "Pragma: no-cache" \
        -w "%{http_code}" \
        -o "$output" \
        "$url" 2>/dev/null || true
    )
  fi

  # Tentativa 3: Se ainda deu 403 ou falhou, recorrer a mirrors de alta disponibilidade
  if [[ ("$http_status" != "200" || ! -s "$output") && "$url" == https://github.com/* ]]; then
    log_warn "Download direto do GitHub retornou HTTP ${http_status:-000} (possível bloqueio 403 de IP/WAF)."
    log_info "Ativando mirror de alta disponibilidade..."
    rm -f "$output" 2>/dev/null || true

    mirrors=(
      "https://ghfast.top/${url}"
      "https://ghproxy.net/${url}"
      "https://mirror.ghproxy.com/${url}"
    )

    for mirror_url in "${mirrors[@]}"; do
      http_status=$(
        curl -fsSL \
          -A "$DEFAULT_USER_AGENT" \
          --connect-timeout 12 \
          --max-time 60 \
          -w "%{http_code}" \
          -o "$output" \
          "$mirror_url" 2>/dev/null || true
      )
      if [[ "$http_status" == "200" && -s "$output" ]]; then
        log_success "Download concluído com sucesso via mirror de contingência."
        break
      fi
      rm -f "$output" 2>/dev/null || true
    done
  fi

  if [[ "$http_status" != "200" ]]; then
    log_error "Falha ao baixar: $url (HTTP ${http_status:-falha de conexão})"
    log_info "Dica: Se sua VPS estiver enfrentando bloqueio 403 pelo Cloudflare/GitHub, aguarde alguns minutos ou utilize proxy."
    exit 1
  fi
  if [[ ! -s "$output" ]]; then
    log_error "Download vazio: $url"
    exit 1
  fi
}

file_sha256() {
  local file="$1"
  if has_command sha256sum; then
    sha256sum "$file" | awk '{print $1}'
  elif has_command shasum; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    wc -c <"$file" | tr -d ' '
  fi
}

extract_json_string_field() {
  local json="$1"
  local field="$2"
  echo "$json" \
    | grep -oE "\"${field}\"[[:space:]]*:[[:space:]]*\"[^\"]+\"" \
    | head -n1 \
    | sed -E "s/.*\"${field}\"[[:space:]]*:[[:space:]]*\"([^\"]+)\".*/\1/"
}

fetch_latest_release_tag() {
  local repo="$1"
  local json tag redirect_loc atom_tag

  # 1. API oficial (com User-Agent)
  json=$(curl -fsSL -A "$DEFAULT_USER_AGENT" --connect-timeout 4 --max-time 8 \
    -H "Cache-Control: no-cache" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null || true)

  tag=$(extract_json_string_field "$json" "tag_name")
  if [[ -n "$tag" ]]; then
    echo "$tag"
    return 0
  fi

  # 2. Redirecionamento HTTP 302 web (imune a limite de taxa da API)
  redirect_loc=$(curl -sI -A "$DEFAULT_USER_AGENT" --connect-timeout 5 --max-time 10 \
    "https://github.com/${repo}/releases/latest" 2>/dev/null | grep -i '^location:' | tr -d '\r\n' || true)
  tag=$(echo "$redirect_loc" | sed -E 's/.*\/tag\/([^\/]+).*/\1/' || true)
  if [[ -n "$tag" ]]; then
    echo "$tag"
    return 0
  fi

  # 3. Feed Atom
  atom_tag=$(curl -fsSL -A "$DEFAULT_USER_AGENT" --connect-timeout 5 --max-time 10 \
    "https://github.com/${repo}/releases.atom" 2>/dev/null \
    | grep -oE '/releases/tag/[^"'\''<> ]+' | sed 's|/releases/tag/||' | grep -v 'menu-' | head -n1 || true)
  if [[ -n "$atom_tag" ]]; then
    echo "$atom_tag"
    return 0
  fi

  return 1
}

resolve_repo_main_sha() {
  local json sha
  json=$(curl -fsSL -A "$DEFAULT_USER_AGENT" --connect-timeout 5 --max-time 10 \
    -H "Cache-Control: no-cache" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${REPO}/commits/main" 2>/dev/null || true)
  sha=$(extract_json_string_field "$json" "sha")
  if [[ -z "$sha" || ${#sha} -lt 7 ]]; then
    return 1
  fi
  echo "$sha"
}

verify_checksum() {
  local filename="$1"
  local sha_file="${filename}.sha256"
  local http_status

  http_status=$(curl -fsSL -A "$DEFAULT_USER_AGENT" -w "%{http_code}" -o "$sha_file" "${DOWNLOAD_URL}.sha256" 2>/dev/null || true)
  if [[ "$http_status" != "200" || ! -s "$sha_file" ]]; then
    rm -f "$sha_file" 2>/dev/null || true
    http_status=$(curl -fsSL -A "$DEFAULT_USER_AGENT" -w "%{http_code}" -o "$sha_file" "https://ghfast.top/${DOWNLOAD_URL}.sha256" 2>/dev/null || true)
  fi

  if [[ "$http_status" != "200" || ! -s "$sha_file" ]]; then
    log_warn "Arquivo SHA256 não encontrado. Pulando verificação..."
    return 0
  fi

  log_info "Verificando integridade com SHA256..."
  if ! (cd "$TMP_DIR" && run_checksum_verify "$sha_file"); then
    log_error "Checksum inválido para $filename"
    exit 1
  fi
}

normalize_udpgw_release_tag() {
  local tag="$1"
  tag="${tag//$'\r'/}"
  tag="${tag#"${tag%%[![:space:]]*}"}"
  tag="${tag%"${tag##*[![:space:]]}"}"
  [[ -z "$tag" ]] && return 1
  [[ "$tag" == v* ]] || tag="v${tag}"
  echo "$tag"
}

verify_udpgw_checksum() {
  local filename="$1"
  local tag="$2"
  local sums_file="SHA256SUMS"
  local sums_url expected actual http_status

  tag=$(normalize_udpgw_release_tag "$tag" || echo "$tag")
  sums_url="https://github.com/${UDPGW_REPO}/releases/download/${tag}/${sums_file}"

  http_status=$(curl -fsSL -A "$DEFAULT_USER_AGENT" -w "%{http_code}" -o "$sums_file" "$sums_url" 2>/dev/null || true)
  if [[ "$http_status" != "200" || ! -s "$sums_file" ]]; then
    rm -f "$sums_file" 2>/dev/null || true
    http_status=$(curl -fsSL -A "$DEFAULT_USER_AGENT" -w "%{http_code}" -o "$sums_file" "https://ghfast.top/${sums_url}" 2>/dev/null || true)
  fi

  if [[ "$http_status" != "200" || ! -s "$sums_file" ]]; then
    log_warn "SHA256SUMS não encontrado em ${tag}. Pulando verificação..."
    return 0
  fi

  expected=$(grep -E "[[:space:]]${filename}$" "$sums_file" | awk '{print $1}' | head -n1)
  if [[ -z "$expected" ]]; then
    log_warn "Entrada SHA256 não encontrada para ${filename}. Pulando verificação..."
    return 0
  fi

  actual=$(file_sha256 "$filename")
  if [[ "$actual" != "$expected" ]]; then
    log_error "Checksum inválido para ${filename}"
    log_info "Esperado: ${expected}"
    log_info "Obtido:   ${actual}"
    exit 1
  fi

  log_success "Integridade SHA256 verificada (${filename})."
}

find_service_files_by_exec() {
  local pattern="$1"
  local dir service_file

  for dir in /etc/systemd/system /lib/systemd/system; do
    [[ -d "$dir" ]] || continue
    for service_file in "$dir"/*.service; do
      [[ -f "$service_file" ]] || continue
      grep -qE "$pattern" "$service_file" 2>/dev/null && echo "$service_file"
    done
  done | sort -u
}

has_active_proxy_process() {
  if has_command pgrep; then
    pgrep -f '/usr/local/bin/proxy-server' >/dev/null 2>&1 && return 0
    pgrep -f '/usr/local/bin/proxy ' >/dev/null 2>&1 && return 0
  fi
  return 1
}

has_prior_installation() {
  local current

  current=$(get_installed_version 2>/dev/null || true)
  [[ -n "$current" ]] && return 0
  [[ -f /etc/proxy/token || -f /etc/vtproxy/proxy.token ]] && return 0
  [[ -d /etc/proxy/conf.d ]] && return 0
  has_existing_services && return 0
  has_active_proxy_process && return 0
  return 1
}
has_udpgw_service() {
  has_systemd || return 1
  [[ -f /etc/systemd/system/udpgw.service ]] && return 0
  local services=()
  read_nonempty_lines services < <(list_all_udpgw_services)
  [[ ${#services[@]} -gt 0 ]]
}

list_all_udpgw_services() {
  local services=() service_file service_name

  if ! has_systemd; then
    return 0
  fi

  while IFS= read -r service_file; do
    service_name="$(basename "$service_file")"
    [[ " ${services[*]} " == *" $service_name "* ]] || services+=("$service_name")
  done < <(find_service_files_by_exec 'ExecStart=.*/udpgw( |$)')

  for service_file in /etc/systemd/system/udpgw-*.service; do
    [[ -f "$service_file" ]] || continue
    service_name="$(basename "$service_file")"
    [[ " ${services[*]} " == *" $service_name "* ]] || services+=("$service_name")
  done

  if [[ -f /etc/systemd/system/udpgw.service ]]; then
    [[ " ${services[*]} " == *" udpgw.service "* ]] || services+=("udpgw.service")
  fi

  if [[ ${#services[@]} -gt 0 ]]; then
    printf '%s\n' "${services[@]}"
  fi
}

has_active_udpgw_process() {
  if has_command pgrep; then
    pgrep -f '/usr/local/bin/udpgw' >/dev/null 2>&1 && return 0
  fi
  return 1
}

escape_sed_replacement() {
  printf '%s' "$1" | sed 's/[\\/&|]/\\&/g'
}

safe_sed_inplace() {
  local service_file="$1"
  shift

  if ! run_privileged sed -Ei "$@" "$service_file"; then
    log_warn "Falha ao atualizar $(basename "$service_file") — continuando..."
    return 1
  fi
}

has_systemd() {
  command -v systemctl >/dev/null 2>&1
}

list_proxy_services() {
  if ! has_systemd; then
    return 0
  fi

  systemctl list-units --type=service --all --no-legend 'proxy-*.service' 'vtproxy.service' 2>/dev/null \
    | awk '{print $1}' \
    | grep -E '^(proxy-[0-9]+\.service|vtproxy\.service)$' || true
}

list_all_proxy_services() {
  local services=() service_file service_name

  if ! has_systemd; then
    return 0
  fi

  while IFS= read -r service_file; do
    service_name="$(basename "$service_file")"
    [[ " ${services[*]} " == *" $service_name "* ]] || services+=("$service_name")
  done < <(find_service_files_by_exec 'ExecStart=.*(/usr/local/bin/proxy-server|/usr/local/bin/proxy)( |$)')

  while IFS= read -r service_name; do
    service_name="${service_name//$'\r'/}"
    [[ -n "$service_name" ]] && [[ " ${services[*]} " != *" $service_name "* ]] && services+=("$service_name")
  done < <(
    systemctl list-unit-files --type=service --no-legend 'proxy-*.service' 2>/dev/null \
      | awk '{print $1}' \
      | grep -E '^proxy-[0-9]+\.service$' || true
  )

  for service_file in /etc/systemd/system/proxy-*.service /etc/systemd/system/vtproxy.service; do
    [[ -f "$service_file" ]] || continue
    service_name="$(basename "$service_file")"
    [[ " ${services[*]} " == *" $service_name "* ]] || services+=("$service_name")
  done

  if [[ ${#services[@]} -gt 0 ]]; then
    printf '%s\n' "${services[@]}"
  fi
}

has_proxy_services() {
  local services=()
  read_nonempty_lines services < <(list_all_proxy_services)
  [[ ${#services[@]} -gt 0 ]]
}

has_existing_services() {
  has_proxy_services || has_udpgw_service
}

capture_active_services() {
  ACTIVE_PROXY_SERVICES=()
  ACTIVE_UDPGW=false
  ACTIVE_UDPGW_SERVICES=()

  if ! has_systemd; then
    return 0
  fi

  local services=() service
  read_nonempty_lines services < <(list_all_proxy_services)
  for service in "${services[@]}"; do
    if systemctl is-active --quiet "$service" 2>/dev/null; then
      ACTIVE_PROXY_SERVICES+=("$service")
    fi
  done

  read_nonempty_lines services < <(list_all_udpgw_services)
  for service in "${services[@]}"; do
    if systemctl is-active --quiet "$service" 2>/dev/null; then
      ACTIVE_UDPGW_SERVICES+=("$service")
      ACTIVE_UDPGW=true
    fi
  done

  if [[ "$ACTIVE_UDPGW" != true ]] && has_active_udpgw_process; then
    ACTIVE_UDPGW=true
  fi

  if [[ ${#ACTIVE_PROXY_SERVICES[@]} -eq 0 ]] && has_active_proxy_process; then
    log_warn "Processo proxy em execução detectado sem unit systemd conhecido."
  fi
}

stop_proxy_services() {
  local services=() service
  read_nonempty_lines services < <(list_all_proxy_services)
  [[ ${#services[@]} -eq 0 ]] && return 0

  log_info "Parando ${#services[@]} serviço(s) do proxy..."
  for service in "${services[@]}"; do
    run_privileged systemctl stop "$service" || log_warn "Não foi possível parar $service"
  done
}

restart_proxy_services() {
  local services=() service

  # Se qualquer serviço proxy estava ativo antes, ou em modo update/reinstall, reinicia os serviços existentes atuais
  if [[ "$MODE" == "update" || "$MODE" == "reinstall" || ${#ACTIVE_PROXY_SERVICES[@]} -gt 0 ]]; then
    read_nonempty_lines services < <(list_all_proxy_services)
  else
    return 0
  fi
  [[ ${#services[@]} -eq 0 ]] && return 0

  log_info "Reiniciando ${#services[@]} serviço(s) do proxy..."
  for service in "${services[@]}"; do
    run_privileged systemctl restart "$service" || log_warn "Não foi possível reiniciar $service"
  done
}


stop_udpgw_server() {
  local services=() service
  read_nonempty_lines services < <(list_all_udpgw_services)
  [[ ${#services[@]} -eq 0 ]] && return 0

  log_info "Parando ${#services[@]} serviço(s) udpgw..."
  for service in "${services[@]}"; do
    run_privileged systemctl stop "$service" || log_warn "Não foi possível parar $service"
  done
}

restart_udpgw_server() {
  local services=() service has_port_services=false

  if ! has_udpgw_service; then
    return 0
  fi

  for service_file in /etc/systemd/system/udpgw-*.service; do
    [[ -f "$service_file" ]] && has_port_services=true && break
  done

  if [[ "$MODE" == "update" || "$MODE" == "reinstall" ]]; then
    read_nonempty_lines services < <(list_all_udpgw_services)
  elif [[ ${#ACTIVE_UDPGW_SERVICES[@]} -gt 0 ]]; then
    services=("${ACTIVE_UDPGW_SERVICES[@]}")
  elif [[ "$ACTIVE_UDPGW" == true ]]; then
    read_nonempty_lines services < <(list_all_udpgw_services)
  else
    return 0
  fi
  [[ ${#services[@]} -eq 0 ]] && return 0

  log_info "Reiniciando ${#services[@]} serviço(s) udpgw..."
  for service in "${services[@]}"; do
    if [[ "$service" == "udpgw.service" && "$has_port_services" == true ]]; then
      run_privileged systemctl disable udpgw 2>/dev/null || true
      run_privileged systemctl stop udpgw 2>/dev/null || true
      continue
    fi
    run_privileged systemctl enable "$service" 2>/dev/null || true
    if ! run_privileged systemctl restart "$service"; then
      log_warn "Não foi possível reiniciar $service."
      log_info "Verifique: journalctl -u ${service%.service} -n 30 --no-pager"
      continue
    fi
    if systemctl is-active --quiet "$service" 2>/dev/null; then
      log_success "${service} ativo."
    else
      log_warn "${service} não ficou ativo após restart."
    fi
  done
}

sync_udpgw_service() {
  local udpgw_bin="${INSTALL_DIR}/${UDPGW_BINARY_NAME}"
  local services=() service_file

  read_nonempty_lines services < <(list_all_udpgw_services)
  [[ ${#services[@]} -eq 0 ]] && return 0

  for service_file in "${services[@]}"; do
    service_file="/etc/systemd/system/${service_file}"
    [[ -f "$service_file" ]] || continue
    safe_sed_inplace "$service_file" \
      -e "s|/usr/local/bin/udpgw|${udpgw_bin}|g" \
      -e "s|${INSTALL_DIR}/udpgw|${udpgw_bin}|g" || true
  done
}

# Desativa BadVPN externo, remove units/binário e ativa udpgw.internal no JSON.
# Sempre executado em install/update — migração automática para o motor embutido.
disable_and_remove_legacy_udpgw() {
  local svc path
  local removed=0
  local services=()

  log_info "Migrando BadVPN/UDPGW externo → motor interno do proxy..."

  read_nonempty_lines services < <(list_all_udpgw_services)
  for svc in "${services[@]}"; do
    svc="${svc%.service}"
    run_privileged systemctl stop "$svc" 2>/dev/null || true
    run_privileged systemctl disable "$svc" 2>/dev/null || true
    path="/etc/systemd/system/${svc}.service"
    if [[ -f "$path" ]]; then
      run_privileged rm -f "$path" || true
      removed=$((removed + 1))
    fi
  done

  for path in /etc/systemd/system/udpgw.service /etc/systemd/system/udpgw-*.service; do
    [[ -e "$path" ]] || continue
    [[ -f "$path" ]] || continue
    svc=$(basename "$path" .service)
    run_privileged systemctl stop "$svc" 2>/dev/null || true
    run_privileged systemctl disable "$svc" 2>/dev/null || true
    run_privileged rm -f "$path" || true
    removed=$((removed + 1))
  done

  # Remove binário e configs legados do VeltrixUPGW
  if [[ -x "${INSTALL_DIR}/${UDPGW_BINARY_NAME}" ]] || [[ -f "${INSTALL_DIR}/${UDPGW_BINARY_NAME}" ]]; then
    run_privileged rm -f "${INSTALL_DIR}/${UDPGW_BINARY_NAME}" || true
    log_info "Binário legado ${INSTALL_DIR}/${UDPGW_BINARY_NAME} removido."
  fi
  run_privileged rm -f "$UDPGW_VERSION_FILE" 2>/dev/null || true
  run_privileged rm -rf /etc/udpgw 2>/dev/null || true

  if has_systemd; then
    run_privileged systemctl daemon-reload 2>/dev/null || true
    run_privileged systemctl reset-failed 2>/dev/null || true
  fi

  ensure_udpgw_internal_config

  if [[ $removed -gt 0 ]]; then
    log_success "BadVPN externo removido (${removed} unit(s)); udpgw.internal=true no config.json."
  else
    log_info "udpgw.internal=true garantido no config.json (faixa 7100–7900)."
  fi
}

ensure_udpgw_internal_config() {
  local token="${PROXY_TOKEN:-}"
  [[ -z "$token" ]] && token=$(load_saved_proxy_token || true)
  ensure_proxy_json_config "$token"

  if [[ ! -f "$PROXY_JSON_FILE" ]]; then
    return 0
  fi

  if command -v python3 >/dev/null 2>&1; then
    run_privileged python3 -c '
import json
p = "/etc/proxyvt/config.json"
try:
    with open(p, "r", encoding="utf-8") as f:
        d = json.load(f)
    changed = False
    if "udpgw" not in d or not isinstance(d.get("udpgw"), dict):
        d["udpgw"] = {"internal": True, "port_min": 7100, "port_max": 7900}
        changed = True
    elif d["udpgw"].get("internal") is not True:
        d["udpgw"]["internal"] = True
        changed = True
    if isinstance(d.get("udpgw"), dict):
        u = d["udpgw"]
        if not isinstance(u.get("port_min"), int) or int(u.get("port_min") or 0) <= 0:
            u["port_min"] = 7100
            changed = True
        if not isinstance(u.get("port_max"), int) or int(u.get("port_max") or 0) <= 0:
            u["port_max"] = 7900
            changed = True
    if changed:
        with open(p, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=2, ensure_ascii=False)
            f.write("\n")
except Exception:
    pass
' 2>/dev/null || true
  fi
}

load_saved_proxy_token() {
  local file
  for file in /etc/vtproxy/proxy.token /etc/proxy/token "${HOME:-/root}/.proxy_token"; do
    if [[ -f "$file" ]]; then
      tr -d '\r\n' <"$file"
      return 0
    fi
  done
}

sync_proxy_service_executables() {
  local service_file new_bin="${INSTALL_DIR}/${BINARY_NAME}"

  while IFS= read -r service_file; do
    [[ -f "$service_file" ]] || continue
    safe_sed_inplace "$service_file" \
      -e "s|ExecStart=${INSTALL_DIR}/${LEGACY_BINARY_NAME}([^-a-zA-Z])|ExecStart=${new_bin}\1|g" \
      -e "s|ExecStart=${INSTALL_DIR}/${BINARY_NAME}|ExecStart=${new_bin}|g" || true
  done < <(find_service_files_by_exec 'ExecStart=.*(/usr/local/bin/proxy-server|/usr/local/bin/proxy)( |$)')

  for service_file in /etc/systemd/system/proxy-*.service; do
    [[ -f "$service_file" ]] || continue
    safe_sed_inplace "$service_file" \
      -e "s|ExecStart=${INSTALL_DIR}/${LEGACY_BINARY_NAME}([^-a-zA-Z])|ExecStart=${new_bin}\1|g" \
      -e "s|ExecStart=${INSTALL_DIR}/${BINARY_NAME}|ExecStart=${new_bin}|g" || true
  done
}

# --domain was removed from the proxy binary; old units still carry it and fail
# with "flag provided but not defined". Strip on every update/reinstall.
strip_legacy_proxy_flags() {
  local service_file conf_file stripped=0

  while IFS= read -r service_file; do
    [[ -f "$service_file" ]] || continue
    if grep -qE -- '--domain(=[^[:space:]]*)?' "$service_file"; then
      safe_sed_inplace "$service_file" -e 's/[[:space:]]+--domain(=[^[:space:]]*)?//g' || true
      stripped=$((stripped + 1))
    fi
  done < <(find_service_files_by_exec 'ExecStart=.*(/usr/local/bin/proxy-server|/usr/local/bin/proxy)( |$)')

  for service_file in /etc/systemd/system/proxy-*.service; do
    [[ -f "$service_file" ]] || continue
    if grep -qE -- '--domain(=[^[:space:]]*)?' "$service_file"; then
      safe_sed_inplace "$service_file" -e 's/[[:space:]]+--domain(=[^[:space:]]*)?//g' || true
      stripped=$((stripped + 1))
    fi
  done

  for conf_file in /etc/proxy/conf.d/proxy-*.conf; do
    [[ -f "$conf_file" ]] || continue
    if grep -qE '^DOMAIN=' "$conf_file"; then
      safe_sed_inplace "$conf_file" -e 's/^DOMAIN=.*/DOMAIN=false/' || true
    fi
  done

  if [[ "$stripped" -gt 0 ]]; then
    log_info "Removida flag legada --domain de ${stripped} unit(s) systemd."
  fi
}

sync_proxy_service_tokens() {
  local token="$1"
  local service_file safe_token

  [[ -n "$token" ]] || return 0
  safe_token=$(escape_sed_replacement "$token")

  while IFS= read -r service_file; do
    [[ -f "$service_file" ]] || continue
    if grep -q -- '--token=' "$service_file"; then
      safe_sed_inplace "$service_file" "s|--token=[^ ]+|--token=${safe_token}|g" || true
    fi
  done < <(find_service_files_by_exec 'ExecStart=.*(/usr/local/bin/proxy-server|/usr/local/bin/proxy)( |$)')

  for service_file in /etc/systemd/system/proxy-*.service /etc/systemd/system/vtproxy.service; do
    [[ -f "$service_file" ]] || continue
    if grep -q -- '--token=' "$service_file"; then
      safe_sed_inplace "$service_file" "s|--token=[^ ]+|--token=${safe_token}|g" || true
    fi
  done

  if [[ -f "/etc/proxyvt/config.json" ]]; then
    if command -v python3 >/dev/null 2>&1; then
      run_privileged python3 -c '
import json, sys
p = "/etc/proxyvt/config.json"
try:
    with open(p, "r", encoding="utf-8") as f:
        d = json.load(f)
    if d.get("token") != sys.argv[1]:
        d["token"] = sys.argv[1]
        with open(p, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=2, ensure_ascii=False)
            f.write("\n")
except Exception:
    pass
' "$token" 2>/dev/null || true
    else
      safe_sed_inplace "/etc/proxyvt/config.json" "s|\"token\"[[:space:]]*:[[:space:]]*\"[^\"]*\"|\"token\": \"${safe_token}\"|g" || true
    fi
  fi
}

calculate_dynamic_gomemlimit() {
  local total_ram_mb=0
  if [[ -f /proc/meminfo ]]; then
    local total_ram_kb
    total_ram_kb=$(grep -E '^MemTotal:' /proc/meminfo 2>/dev/null | awk '{print $2}')
    if [[ -n "$total_ram_kb" && "$total_ram_kb" =~ ^[0-9]+$ ]]; then
      total_ram_mb=$(( total_ram_kb / 1024 ))
    fi
  fi
  if (( total_ram_mb <= 0 )) && command -v free >/dev/null 2>&1; then
    total_ram_mb=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')
  fi

  if (( total_ram_mb <= 0 )); then
    echo "620MiB"
    return 0
  fi

  if (( total_ram_mb <= 600 )); then
    echo "280MiB"
  elif (( total_ram_mb <= 1200 )); then
    echo "620MiB"
  elif (( total_ram_mb <= 2200 )); then
    echo "1400MiB"
  elif (( total_ram_mb <= 4500 )); then
    echo "2800MiB"
  else
    local calculated=$(( total_ram_mb * 70 / 100 ))
    echo "${calculated}MiB"
  fi
}

ensure_service_limit_nofile() {
  local service_file
  for service_file in /etc/systemd/system/proxy-*.service /etc/systemd/system/vtproxy.service /etc/systemd/system/udpgw-*.service /etc/systemd/system/udpgw.service; do
    [[ -f "$service_file" ]] || continue
    if grep -qE '^[[:space:]]*LimitNOFILE=' "$service_file"; then
      safe_sed_inplace "$service_file" -e 's/^[[:space:]]*LimitNOFILE=.*/LimitNOFILE=65536/' || true
    else
      safe_sed_inplace "$service_file" -e '/^\[Service\]/a LimitNOFILE=65536' || true
    fi
  done

  local gomemlimit
  gomemlimit=$(calculate_dynamic_gomemlimit 2>/dev/null || echo "620MiB")

  for service_file in /etc/systemd/system/proxy-*.service /etc/systemd/system/vtproxy.service; do
    [[ -f "$service_file" ]] || continue
    if grep -q 'GOMEMLIMIT' "$service_file"; then
      safe_sed_inplace "$service_file" -e 's/Environment="GOMEMLIMIT=[^"]*"/Environment="GOMEMLIMIT='"${gomemlimit}"'"/' || true
      safe_sed_inplace "$service_file" -e 's/Environment="GOGC=[^"]*"/Environment="GOGC=100"/' || true
    else
      safe_sed_inplace "$service_file" -e '/^\[Service\]/a Environment="GOMEMLIMIT='"${gomemlimit}"'"\nEnvironment="GOGC=100"' || true
    fi
  done
}

extract_or_ensure_proxy_conf() {
  local port="$1"
  local service_file="$2"
  local conf_file="/etc/proxy/conf.d/proxy-${port}.conf"

  run_privileged mkdir -p "/etc/proxy/conf.d" "/var/log/proxy" 2>/dev/null || true

  if [[ -f "$conf_file" ]]; then
    if grep -q '^ENABLED=' "$conf_file"; then
      safe_sed_inplace "$conf_file" -e 's/^ENABLED=.*/ENABLED=true/' || true
    else
      echo "ENABLED=true" | run_privileged tee -a "$conf_file" >/dev/null || true
    fi
    return 0
  fi

  local exec_line=""
  if [[ -f "$service_file" ]]; then
    exec_line=$(grep -E '^ExecStart=' "$service_file" 2>/dev/null | head -n1 | sed 's/^ExecStart=//')
  fi

  local ssl="false" cert="" cert_internal="true"
  local response="VTProxy" buffer="32768"

  [[ "$exec_line" == *":ssl"* ]] && ssl="true"
  if [[ "$exec_line" =~ --cert=([^ ]+) ]]; then
    cert="${BASH_REMATCH[1]}"
    cert_internal="false"
  fi
  if [[ "$exec_line" =~ --response=([^ ]+) ]]; then
    response="${BASH_REMATCH[1]}"
  fi
  if [[ "$exec_line" =~ --buffer-size=([0-9]+) ]]; then
    buffer="${BASH_REMATCH[1]}"
  fi

  cat <<EOF | run_privileged tee "$conf_file" >/dev/null
PORT=$port
ENABLED=true
SSL_ENABLED=$ssl
SSL_CERT_PATH=$cert
CERT_INTERNAL=$cert_internal
HTTP_RESPONSE=$response
BUFFER_SIZE=$buffer
DOMAIN=false
MAX_CONNECTIONS=0
WRITE_TIMEOUT=60
IDLE_TIMEOUT=120
LOG_LEVEL=info
SSH_PORT=22
DISPLAY_BANNER=true
EOF
}

PROXY_JSON_DIR="/etc/proxyvt"
PROXY_JSON_FILE="/etc/proxyvt/config.json"
PROXY_LOG_DIR="/var/log/proxy"
PROXY_LOG_FILE="/var/log/proxy/proxy.log"
XRAY_LEGACY_DEFAULT="/usr/local/etc/xray/config.json"

detect_xray_legacy_config() {
  local p
  for p in \
    "/usr/local/etc/xray/config.json" \
    "/etc/xray/config.json" \
    "/usr/local/x-ui/bin/config.json" \
    "/usr/local/etc/v2ray/config.json" \
    "/etc/v2ray/config.json" \
    "/etc/x-ui/x-ui.json"
  do
    if [[ -s "$p" ]]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  printf '%s\n' "$XRAY_LEGACY_DEFAULT"
  return 1
}

write_xray_legacy_stub() {
  local path="${1:-$XRAY_LEGACY_DEFAULT}"
  if [[ -s "$path" ]]; then
    return 0
  fi
  run_privileged mkdir -p "$(dirname "$path")" 2>/dev/null || true
  cat <<'XRAYSTUB' | run_privileged tee "$path" >/dev/null
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "vless-in",
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "8fc81ef3-0156-4888-a89d-4520c38d7a3a",
            "email": "user@example.com"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": {
          "path": "/vtxray"
        }
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom"
    }
  ]
}
XRAYSTUB
}

prepare_xray_legacy_config() {
  local path
  path="$(detect_xray_legacy_config)" || true
  if [[ ! -s "$path" ]]; then
    path="$XRAY_LEGACY_DEFAULT"
    write_xray_legacy_stub "$path"
  fi
  export PROXYVT_XRAY_LEGACY_CONFIG="$path"
  printf '%s\n' "$path"
}

normalize_dnstt_config() {
  [[ -f "$PROXY_JSON_FILE" ]] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  run_privileged python3 -c '
import json, os, re, shutil, stat, sys, tempfile

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    config = json.load(f)
changed = False
targets = [(config, "dnstt_udp")]
if isinstance(config.get("dnstt"), dict):
    targets.append((config["dnstt"], "udp"))
for section, key in targets:
    value = section.get(key)
    if isinstance(value, bool) or not isinstance(value, (str, int)):
        continue
    port = str(value).strip()
    if re.fullmatch(r"[0-9]+", port) and 1 <= int(port) <= 65535:
        section[key] = ":" + str(int(port))
        changed = True
if changed:
    original = os.stat(path)
    backup = path + ".dnstt-udp.bak"
    if not os.path.exists(backup):
        shutil.copy2(path, backup)
    fd, temporary = tempfile.mkstemp(prefix=".dnstt-", dir=os.path.dirname(os.path.abspath(path)))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            os.fchmod(f.fileno(), stat.S_IMODE(original.st_mode))
            os.fchown(f.fileno(), original.st_uid, original.st_gid)
            json.dump(config, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print("DNSTT: porta UDP numérica corrigida para o formato :porta.")
' "$PROXY_JSON_FILE"
}

ensure_proxy_json_config() {
  local token="${1:-}"
  [[ -z "$token" ]] && token="$PROXY_TOKEN"
  [[ -z "$token" ]] && token=$(load_saved_proxy_token || true)

  prepare_xray_legacy_config >/dev/null || true
  run_privileged mkdir -p "$PROXY_JSON_DIR" "$PROXY_LOG_DIR" "/var/lib/vtproxy" 2>/dev/null || true

  if [[ ! -f "$PROXY_JSON_FILE" ]]; then
    if [[ -x "/usr/local/bin/proxy-server" ]] && /usr/local/bin/proxy-server --dump-config >/dev/null 2>&1; then
      /usr/local/bin/proxy-server --dump-config 2>/dev/null | run_privileged tee "$PROXY_JSON_FILE" >/dev/null || true
    fi
  fi

  if [[ ! -s "$PROXY_JSON_FILE" ]] && command -v python3 >/dev/null 2>&1; then
    run_privileged python3 -c '
import json, os, sys
path = "/etc/proxyvt/config.json"
token = sys.argv[1] if len(sys.argv) > 1 else ""
legacy_path = os.environ.get("PROXYVT_XRAY_LEGACY_CONFIG") or "/usr/local/etc/xray/config.json"
default_cfg = {
  "token": token,
  "ports": ["80", "443:ssl"],
  "disabled_ports": [],
  "log_level": "error",
  "log_file": "/var/log/proxy/proxy.log",
  "buffer_size": 32768,
  "max_connections": 0,
  "idle_timeout": 0,
  "write_timeout": 0,
  "cert": "",
  "cert_internal": True,
  "display_banner": True,
  "response": "VeltrixProxy",
  "multistatus": True,
  "multistatus_ports": "",
  "ulimit": 65536,
  "ssh": {
    "internal": True,
    "internal_port": 0,
    "port": 22,
    "auth": "shadow",
    "auth_file": "",
    "allow_root": True,
    "banner": "SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3",
    "banner_enable": True,
    "banner_file": "/etc/bannerssh"
  },
  "btun": {
    "enable": True,
    "tun": "btun0",
    "subnet": "10.77.0.0/16",
    "subnet6": "fd77::/64",
    "auth": "shadow",
    "auth_file": "/etc/btun/users",
    "udp_port": 0
  },
  "limits": {
    "enable": True,
    "default_user_limit": 0,
    "passwd_file": "/etc/passwd",
    "expire_check_interval": "1m"
  },
  "xhttp": {
    "path": "/ssh",
    "grace": 15,
    "idle": 60
  },
  "dnstt": {
    "enable": False,
    "domain": "",
    "udp": ":53",
    "privkey": "",
    "privkey_file": "/etc/dnstt/server.key",
    "fallback": "",
    "upstream": "",
    "mtu": 1232,
    "record_types": "auto"
  },
  "ztun": {
    "enable": True,
    "upstream": "",
    "auth": "shadow",
    "auth_file": "",
    "idle": 180
  },
  "hcr": {
    "enable": True,
    "target": "",
    "transport": "auto",
    "tls_cert": "",
    "tls_key": "",
    "tls_internal": True,
    "max_sessions": 128,
    "max_source_sessions": 128,
    "max_connections": 2048,
    "poll_timeout": 8,
    "idle": 120,
    "max_download_frame": 6144,
    "max_replay_bytes": 8388608,
    "session_stats_interval": 10
  },
  "xray": {
    "enable": True,
    "path": "/vtxray",
    "ws_path": "",
    "splithttp_path": "",
    "httpupgrade_path": "",
    "splithttp_config": "",
    "protocols": ["vless", "vmess", "trojan", "socks", "http", "shadowsocks"],
    "transports": ["ws", "splithttp", "httpupgrade", "grpc", "tcp", "mkcp", "hysteria"],
    "grpc_service": "vtxray",
    "h3": True,
    "h3_config": "",
    "udp_listen": "",
    "tcp_finalmask_listen": "",
    "tcp_finalmask_config": "",
    "kcp_listen": "",
    "kcp_tls": False,
    "kcp_cert_file": "",
    "kcp_key_file": "",
    "kcp_config": "",
    "hysteria_listen": "",
    "hysteria_config": "",
    "udp_finalmask_config": "",
    "ss2022_listen": "",
    "ss2022_method": "2022-blake3-aes-128-gcm",
    "ss2022_master_key": "",
    "masque_listen": "",
    "masque_subnet": "10.13.0.1/24",
    "masque_path": "/.well-known/masque/ip/*/*/",
    "wireguard_config": "",
    "xdrive_config": "",
    "native_config": "",
    "sync_passwd": False,
    "traffic_usage_file": "/var/lib/vtproxy/xray-traffic-usage.json",
    "tls": {
      "inherit_port": True,
      "cert_file": "",
      "key_file": "",
      "cert_internal": True
    },
    "legacy": {
      "enable": True,
      "config_file": legacy_path
    }
  },
  "udpgw": {
    "internal": True,
    "port_min": 7100,
    "port_max": 7900
  }
}
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w", encoding="utf-8") as f:
    json.dump(default_cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
' "$token" 2>/dev/null || true
  fi

  # Fallback 100% autossuficiente (sem precisar de Python)
  if [[ ! -s "$PROXY_JSON_FILE" ]]; then
    cat << EOF | run_privileged tee "$PROXY_JSON_FILE" >/dev/null
{
  "token": "${token}",
  "ports": [
    "80",
    "443:ssl"
  ],
  "disabled_ports": [],
  "log_level": "error",
  "log_file": "/var/log/proxy/proxy.log",
  "buffer_size": 32768,
  "max_connections": 0,
  "idle_timeout": 0,
  "write_timeout": 0,
  "cert": "",
  "cert_internal": true,
  "display_banner": true,
  "response": "VeltrixProxy",
  "multistatus": true,
  "multistatus_ports": "",
  "ulimit": 65536,
  "ssh": {
    "internal": true,
    "internal_port": 0,
    "port": 22,
    "auth": "shadow",
    "auth_file": "",
    "allow_root": true,
    "banner": "SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3",
    "banner_enable": true,
    "banner_file": "/etc/bannerssh"
  },
  "btun": {
    "enable": true,
    "tun": "btun0",
    "subnet": "10.77.0.0/16",
    "subnet6": "fd77::/64",
    "auth": "shadow",
    "auth_file": "/etc/btun/users",
    "udp_port": 0
  },
  "limits": {
    "enable": true,
    "default_user_limit": 0,
    "passwd_file": "/etc/passwd",
    "expire_check_interval": "1m"
  },
  "xhttp": {
    "path": "/ssh",
    "grace": 15,
    "idle": 60
  },
  "dnstt": {
    "enable": false,
    "domain": "",
    "udp": ":53",
    "privkey": "",
    "privkey_file": "/etc/dnstt/server.key",
    "fallback": "",
    "upstream": "",
    "mtu": 1232,
    "record_types": "auto"
  },
  "ztun": {
    "enable": true,
    "upstream": "",
    "auth": "shadow",
    "auth_file": "",
    "idle": 180
  },
  "hcr": {
    "enable": true,
    "target": "",
    "transport": "auto",
    "tls_cert": "",
    "tls_key": "",
    "tls_internal": true,
    "max_sessions": 128,
    "max_source_sessions": 128,
    "max_connections": 2048,
    "poll_timeout": 8,
    "idle": 120,
    "max_download_frame": 6144,
    "max_replay_bytes": 8388608,
    "session_stats_interval": 10
  },
  "xray": {
    "enable": true,
    "path": "/vtxray",
    "ws_path": "",
    "splithttp_path": "",
    "httpupgrade_path": "",
    "splithttp_config": "",
    "protocols": ["vless", "vmess", "trojan", "socks", "http", "shadowsocks"],
    "transports": ["ws", "splithttp", "httpupgrade", "grpc", "tcp", "mkcp", "hysteria"],
    "grpc_service": "vtxray",
    "h3": true,
    "h3_config": "",
    "udp_listen": "",
    "tcp_finalmask_listen": "",
    "tcp_finalmask_config": "",
    "kcp_listen": "",
    "kcp_tls": false,
    "kcp_cert_file": "",
    "kcp_key_file": "",
    "kcp_config": "",
    "hysteria_listen": "",
    "hysteria_config": "",
    "udp_finalmask_config": "",
    "ss2022_listen": "",
    "ss2022_method": "2022-blake3-aes-128-gcm",
    "ss2022_master_key": "",
    "masque_listen": "",
    "masque_subnet": "10.13.0.1/24",
    "masque_path": "/.well-known/masque/ip/*/*/",
    "wireguard_config": "",
    "xdrive_config": "",
    "native_config": "",
    "sync_passwd": false,
    "traffic_usage_file": "/var/lib/vtproxy/xray-traffic-usage.json",
    "tls": {
      "inherit_port": true,
      "cert_file": "",
      "key_file": "",
      "cert_internal": true
    },
    "legacy": {
      "enable": true,
      "config_file": "${PROXYVT_XRAY_LEGACY_CONFIG:-/usr/local/etc/xray/config.json}"
    }
  },
  "udpgw": {
    "internal": true,
    "port_min": 7100,
    "port_max": 7900
  }
}
EOF
  fi

  if command -v python3 >/dev/null 2>&1 && [[ -f "$PROXY_JSON_FILE" ]]; then
    run_privileged python3 -c '
import json, os, sys
p = "/etc/proxyvt/config.json"
try:
    with open(p, "r", encoding="utf-8") as f:
        d = json.load(f)
    changed = False
    if "limits" in d and isinstance(d["limits"], dict) and "kill_expired" in d["limits"]:
        d["limits"].pop("kill_expired", None)
        changed = True
    if "kill_expired" in d:
        d.pop("kill_expired", None)
        changed = True
    if not d.get("log_file"):
        d["log_file"] = "/var/log/proxy/proxy.log"
        changed = True
    if sys.argv[1] and (not d.get("token") or d.get("token") != sys.argv[1]):
        d["token"] = sys.argv[1]
        changed = True
    # Multistatus e migracao do alias legado sshplus_multistatus_ports
    if "multistatus" not in d:
        d["multistatus"] = True
        changed = True
    if "multistatus_ports" not in d:
        if "sshplus_multistatus_ports" in d:
            d["multistatus_ports"] = str(d.pop("sshplus_multistatus_ports") or "")
        else:
            d["multistatus_ports"] = ""
        changed = True
    elif "sshplus_multistatus_ports" in d:
        d.pop("sshplus_multistatus_ports", None)
        changed = True
    # BTUN subnet6 (preserva vazio explicito caso o usuario tenha desligado IPv6)
    if "btun" in d and isinstance(d.get("btun"), dict) and "subnet6" not in d["btun"]:
        d["btun"]["subnet6"] = "fd77::/64"
        changed = True
    # Injeta ssh.banner_enable + ssh.banner_file (diretiva OpenSSH Banner) em JSONs antigos
    if "ssh" not in d or not isinstance(d.get("ssh"), dict):
        d["ssh"] = {}
        changed = True
    if "banner_enable" not in d["ssh"]:
        d["ssh"]["banner_enable"] = True
        changed = True
    if "banner_file" not in d["ssh"]:
        d["ssh"]["banner_file"] = "/etc/bannerssh"
        changed = True
    # Injeta seção dnstt (SlowDNS + HTTP Custom + Xray pipeline nativo) em JSONs antigos
    dnstt_defaults = {
        "enable": False,
        "domain": "",
        "udp": ":53",
        "privkey": "",
        "privkey_file": "/etc/dnstt/server.key",
        "fallback": "",
        "upstream": "",
        "mtu": 1232,
        "record_types": "auto",
    }
    if "dnstt" not in d or not isinstance(d.get("dnstt"), dict):
        d["dnstt"] = dict(dnstt_defaults)
        changed = True
    else:
        dn = d["dnstt"]
        for k, v in dnstt_defaults.items():
            if k not in dn:
                dn[k] = v
                changed = True
        if not str(dn.get("record_types") or "").strip():
            dn["record_types"] = "auto"
            changed = True
        if not isinstance(dn.get("mtu"), int) or int(dn.get("mtu") or 0) <= 0:
            dn["mtu"] = 1232
            changed = True
    # Injeta seção ztun ativa em JSONs antigos que ainda não a possuem
    if "ztun" not in d or not isinstance(d.get("ztun"), dict):
        d["ztun"] = {
            "enable": True,
            "upstream": "",
            "auth": "shadow",
            "auth_file": "",
            "idle": 180
        }
        changed = True
    else:
        z = d["ztun"]
        if "enable" not in z:
            z["enable"] = True
            changed = True
        if "upstream" not in z:
            z["upstream"] = ""
            changed = True
        if "auth" not in z or not str(z.get("auth") or "").strip():
            z["auth"] = "shadow"
            changed = True
        if "auth_file" not in z:
            z["auth_file"] = ""
            changed = True
        if "idle" not in z or not isinstance(z.get("idle"), int) or int(z.get("idle") or 0) <= 0:
            z["idle"] = 180
            changed = True
    # Injeta seção hcr (HTTP Custom Relay) em JSONs antigos
    hcr_defaults = {
        "enable": True,
        "target": "",
        "transport": "auto",
        "tls_cert": "",
        "tls_key": "",
        "tls_internal": True,
        "max_sessions": 128,
        "max_source_sessions": 128,
        "max_connections": 2048,
        "poll_timeout": 8,
        "idle": 120,
        "max_download_frame": 6144,
        "max_replay_bytes": 8388608,
        "session_stats_interval": 10,
    }
    if "hcr" not in d or not isinstance(d.get("hcr"), dict):
        d["hcr"] = dict(hcr_defaults)
        changed = True
    else:
        h = d["hcr"]
        for k, v in hcr_defaults.items():
            if k not in h:
                h[k] = v
                changed = True
        if not str(h.get("transport") or "").strip():
            h["transport"] = "auto"
            changed = True
        if not isinstance(h.get("max_sessions"), int) or int(h.get("max_sessions") or 0) <= 0:
            h["max_sessions"] = 128
            changed = True
        if "max_source_sessions" not in h:
            h["max_source_sessions"] = 128
            changed = True
        if not isinstance(h.get("max_connections"), int) or int(h.get("max_connections") or 0) <= 0:
            h["max_connections"] = 2048
            changed = True
        if not isinstance(h.get("poll_timeout"), int) or int(h.get("poll_timeout") or 0) <= 0:
            h["poll_timeout"] = 8
            changed = True
        if not isinstance(h.get("idle"), int) or int(h.get("idle") or 0) <= 0:
            h["idle"] = 120
            changed = True
        if not isinstance(h.get("max_download_frame"), int) or int(h.get("max_download_frame") or 0) <= 0:
            h["max_download_frame"] = 6144
            changed = True
        if not isinstance(h.get("max_replay_bytes"), int) or int(h.get("max_replay_bytes") or 0) <= 0:
            h["max_replay_bytes"] = 8388608
            changed = True
        if "session_stats_interval" not in h:
            h["session_stats_interval"] = 10
            changed = True
    # Injeta seção xray completa em JSONs antigos
    legacy_path = os.environ.get("PROXYVT_XRAY_LEGACY_CONFIG") or "/usr/local/etc/xray/config.json"
    full_protocols = ["vless", "vmess", "trojan", "socks", "http", "shadowsocks"]
    full_transports = ["ws", "splithttp", "httpupgrade", "grpc", "tcp", "mkcp", "hysteria"]
    xray_defaults = {
        "enable": True,
        "path": "/vtxray",
        "ws_path": "",
        "splithttp_path": "",
        "httpupgrade_path": "",
        "splithttp_config": "",
        "protocols": list(full_protocols),
        "transports": list(full_transports),
        "grpc_service": "vtxray",
        "h3": True,
        "h3_config": "",
        "udp_listen": "",
        "tcp_finalmask_listen": "",
        "tcp_finalmask_config": "",
        "kcp_listen": "",
        "kcp_tls": False,
        "kcp_cert_file": "",
        "kcp_key_file": "",
        "kcp_config": "",
        "hysteria_listen": "",
        "hysteria_config": "",
        "udp_finalmask_config": "",
        "ss2022_listen": "",
        "ss2022_method": "2022-blake3-aes-128-gcm",
        "ss2022_master_key": "",
        "masque_listen": "",
        "masque_subnet": "10.13.0.1/24",
        "masque_path": "/.well-known/masque/ip/*/*/",
        "wireguard_config": "",
        "xdrive_config": "",
        "native_config": "",
        "sync_passwd": False,
        "traffic_usage_file": "/var/lib/vtproxy/xray-traffic-usage.json",
        "tls": {
            "inherit_port": True,
            "cert_file": "",
            "key_file": "",
            "cert_internal": True,
        },
        "legacy": {
            "enable": True,
            "config_file": legacy_path,
        },
    }
    if "xray" not in d or not isinstance(d.get("xray"), dict):
        d["xray"] = dict(xray_defaults)
        changed = True
    else:
        x = d["xray"]
        has_new_schema = "traffic_usage_file" in x
        for k, v in xray_defaults.items():
            if k not in x:
                x[k] = v
                changed = True
        if not str(x.get("path") or "").strip():
            x["path"] = "/vtxray"
            changed = True
        if not str(x.get("grpc_service") or "").strip():
            x["grpc_service"] = "vtxray"
            changed = True
        if not str(x.get("ss2022_method") or "").strip():
            x["ss2022_method"] = "2022-blake3-aes-128-gcm"
            changed = True
        if not str(x.get("masque_subnet") or "").strip():
            x["masque_subnet"] = "10.13.0.1/24"
            changed = True
        if not str(x.get("masque_path") or "").strip():
            x["masque_path"] = "/.well-known/masque/ip/*/*/"
            changed = True
        if not str(x.get("traffic_usage_file") or "").strip():
            x["traffic_usage_file"] = "/var/lib/vtproxy/xray-traffic-usage.json"
            changed = True
        if not isinstance(x.get("protocols"), list) or not x.get("protocols"):
            x["protocols"] = list(full_protocols)
            changed = True
        elif not has_new_schema and set(x["protocols"]) in ({"vless", "vmess"}, {"vless", "vmess", "trojan"}):
            x["protocols"] = list(full_protocols)
            changed = True
        if not isinstance(x.get("transports"), list) or not x.get("transports"):
            x["transports"] = list(full_transports)
            changed = True
        elif not has_new_schema and set(x["transports"]) in ({"ws", "splithttp"}, {"ws", "xhttp"}, {"ws", "splithttp", "httpupgrade", "grpc", "tcp"}):
            x["transports"] = list(full_transports)
            changed = True
        if any(str(x.get(fk) or "").strip() for fk in ("ss2022_listen", "masque_listen", "wireguard_config", "xdrive_config")):
            if x.get("sync_passwd") is not True:
                x["sync_passwd"] = True
                changed = True
        elif x.get("sync_passwd") is True and not str(x.get("native_config") or "").strip():
            x["sync_passwd"] = False
            changed = True
        if "tls" not in x or not isinstance(x.get("tls"), dict):
            x["tls"] = dict(xray_defaults["tls"])
            changed = True
        else:
            for tk, tv in xray_defaults["tls"].items():
                if tk not in x["tls"]:
                    x["tls"][tk] = tv
                    changed = True
        if "legacy" not in x or not isinstance(x.get("legacy"), dict):
            x["legacy"] = dict(xray_defaults["legacy"])
            changed = True
        else:
            if "enable" not in x["legacy"]:
                x["legacy"]["enable"] = True
                changed = True
            current = str(x["legacy"].get("config_file") or "").strip()
            if not current:
                x["legacy"]["config_file"] = legacy_path
                changed = True
            elif current != legacy_path and current in ("/etc/xray/config.json", "/usr/local/etc/xray/config.json") and os.path.isfile(legacy_path):
                x["legacy"]["config_file"] = legacy_path
                changed = True
    # Injeta/força udpgw interno (BadVPN embutido no proxy)
    if "udpgw" not in d or not isinstance(d.get("udpgw"), dict):
        d["udpgw"] = {"internal": True, "port_min": 7100, "port_max": 7900}
        changed = True
    else:
        u = d["udpgw"]
        if u.get("internal") is not True:
            u["internal"] = True
            changed = True
        if not isinstance(u.get("port_min"), int) or int(u.get("port_min") or 0) <= 0:
            u["port_min"] = 7100
            changed = True
        if not isinstance(u.get("port_max"), int) or int(u.get("port_max") or 0) <= 0:
            u["port_max"] = 7900
            changed = True
        if int(u.get("port_min") or 0) > int(u.get("port_max") or 0):
            u["port_min"], u["port_max"] = u["port_max"], u["port_min"]
            changed = True
    if changed:
        with open(p, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=2, ensure_ascii=False)
            f.write("\n")
except Exception:
    pass
' "$token" 2>/dev/null || true
  fi

  # Garante diretório de logs e preenche log_file se estiver vazio ("")
  run_privileged mkdir -p "$PROXY_LOG_DIR" 2>/dev/null || true
  if [[ -f "$PROXY_JSON_FILE" ]]; then
    if grep -qE '"log_file"[[:space:]]*:[[:space:]]*""' "$PROXY_JSON_FILE" 2>/dev/null; then
      safe_sed_inplace "$PROXY_JSON_FILE" 's|"log_file"[[:space:]]*:[[:space:]]*""|"log_file": "/var/log/proxy/proxy.log"|g' || true
    fi
  fi
  normalize_dnstt_config
}

migrate_flags_to_json_config() {
  local token="$PROXY_TOKEN"
  [[ -z "$token" ]] && token=$(load_saved_proxy_token || true)

  log_info "Verificando migração de configurações do proxy para JSON (/etc/proxyvt/config.json)..."

  prepare_xray_legacy_config >/dev/null || true
  run_privileged mkdir -p "$PROXY_JSON_DIR" "$PROXY_LOG_DIR" "/var/lib/vtproxy" 2>/dev/null || true

  if ! command -v python3 >/dev/null 2>&1; then
    log_info "Python 3 não detectado; utilizando gerador nativo de config.json."
    ensure_proxy_json_config "$token"
    return 0
  fi

  run_privileged python3 -c '
import json, os, re, glob, sys

json_path = "/etc/proxyvt/config.json"
default_token = sys.argv[1] if len(sys.argv) > 1 else ""
legacy_path = os.environ.get("PROXYVT_XRAY_LEGACY_CONFIG") or "/usr/local/etc/xray/config.json"
full_protocols = ["vless", "vmess", "trojan", "socks", "http", "shadowsocks"]
full_transports = ["ws", "splithttp", "httpupgrade", "grpc", "tcp", "mkcp", "hysteria"]

config = {
    "token": default_token or "",
    "ports": [],
    "disabled_ports": [],
    "log_level": "error",
    "log_file": "/var/log/proxy/proxy.log",
    "buffer_size": 32768,
    "max_connections": 0,
    "idle_timeout": 0,
    "write_timeout": 0,
    "cert": "",
    "cert_internal": True,
    "display_banner": True,
    "response": "VeltrixProxy",
    "multistatus": True,
    "multistatus_ports": "",
    "ulimit": 65536,
    "ssh": {
        "internal": True,
        "internal_port": 0,
        "port": 22,
        "auth": "shadow",
        "auth_file": "",
        "allow_root": True,
        "banner": "SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u3",
        "banner_enable": True,
        "banner_file": "/etc/bannerssh"
    },
    "btun": {
        "enable": True,
        "tun": "btun0",
        "subnet": "10.77.0.0/16",
        "subnet6": "fd77::/64",
        "auth": "shadow",
        "auth_file": "/etc/btun/users",
        "udp_port": 0
    },
    "limits": {
        "enable": True,
        "default_user_limit": 0,
        "passwd_file": "/etc/passwd",
        "expire_check_interval": "1m"
    },
    "xhttp": {
        "path": "/ssh",
        "grace": 15,
        "idle": 60
    },
    "ztun": {
        "enable": True,
        "upstream": "",
        "auth": "shadow",
        "auth_file": "",
        "idle": 180
    },
    "hcr": {
        "enable": True,
        "target": "",
        "transport": "auto",
        "tls_cert": "",
        "tls_key": "",
        "tls_internal": True,
        "max_sessions": 128,
        "max_source_sessions": 128,
        "max_connections": 2048,
        "poll_timeout": 8,
        "idle": 120,
        "max_download_frame": 6144,
        "max_replay_bytes": 8388608,
        "session_stats_interval": 10
    },
    "xray": {
        "enable": True,
        "path": "/vtxray",
        "ws_path": "",
        "splithttp_path": "",
        "httpupgrade_path": "",
        "splithttp_config": "",
        "protocols": list(full_protocols),
        "transports": list(full_transports),
        "grpc_service": "vtxray",
        "h3": True,
        "h3_config": "",
        "udp_listen": "",
        "tcp_finalmask_listen": "",
        "tcp_finalmask_config": "",
        "kcp_listen": "",
        "kcp_tls": False,
        "kcp_cert_file": "",
        "kcp_key_file": "",
        "kcp_config": "",
        "hysteria_listen": "",
        "hysteria_config": "",
        "udp_finalmask_config": "",
        "ss2022_listen": "",
        "ss2022_method": "2022-blake3-aes-128-gcm",
        "ss2022_master_key": "",
        "masque_listen": "",
        "masque_subnet": "10.13.0.1/24",
        "masque_path": "/.well-known/masque/ip/*/*/",
        "wireguard_config": "",
        "xdrive_config": "",
        "native_config": "",
        "sync_passwd": False,
        "traffic_usage_file": "/var/lib/vtproxy/xray-traffic-usage.json",
        "tls": {
            "inherit_port": True,
            "cert_file": "",
            "key_file": "",
            "cert_internal": True
        },
        "legacy": {
            "enable": True,
            "config_file": legacy_path
        }
    },
    "udpgw": {
        "internal": True,
        "port_min": 7100,
        "port_max": 7900
    }
}

has_new_xray_schema = False
if os.path.exists(json_path):
    try:
        with open(json_path, "r", encoding="utf-8") as f:
            existing = json.load(f)
            had_native_ms_ports = "multistatus_ports" in existing
            legacy_ms_ports = existing.get("sshplus_multistatus_ports")
            if isinstance(existing.get("xray"), dict) and "traffic_usage_file" in existing["xray"]:
                has_new_xray_schema = True
            for k, v in existing.items():
                if k == "sshplus_multistatus_ports":
                    continue
                if isinstance(v, dict) and k in config and isinstance(config[k], dict):
                    config[k].update(v)
                else:
                    config[k] = v
            if not had_native_ms_ports and legacy_ms_ports is not None:
                config["multistatus_ports"] = str(legacy_ms_ports)
    except Exception:
        pass

token_files = ["/etc/vtproxy/proxy.token", "/etc/proxy/token", "/root/.proxy_token"]
if not config.get("token"):
    for tf in token_files:
        if os.path.isfile(tf):
            try:
                with open(tf, "r", encoding="utf-8") as f:
                    tok = f.read().strip()
                    if tok:
                        config["token"] = tok
                        break
            except Exception:
                pass

def normalize_port_list(ports_list):
    res = []
    for p in ports_list:
        if isinstance(p, dict):
            p_num = str(p.get("port", "")).strip()
            if p.get("ssl"):
                res.append(f"{p_num}:ssl")
            else:
                res.append(p_num)
        else:
            res.append(str(p).strip())
    return res

found_active = normalize_port_list(config.get("ports", []))
found_disabled = normalize_port_list(config.get("disabled_ports", []))

service_files = glob.glob("/etc/systemd/system/proxy-*.service")
if os.path.isfile("/etc/systemd/system/vtproxy.service"):
    service_files.append("/etc/systemd/system/vtproxy.service")

for sf in service_files:
    try:
        with open(sf, "r", encoding="utf-8") as f:
            content = f.read()
    except Exception:
        continue

    for line in content.splitlines():
        line = line.strip()
        if not line.startswith("ExecStart="):
            continue
        exec_cmd = line[len("ExecStart="):]

        m_tok = re.search(r"--token[= ]([^\s]+)", exec_cmd)
        if m_tok and not config.get("token"):
            config["token"] = m_tok.group(1).strip()

        for m_port in re.finditer(r"--port[= ]([^\s]+)", exec_cmd):
            pval = m_port.group(1).strip()
            if pval and pval not in found_active and pval not in found_disabled:
                found_active.append(pval)

        m_svc_port = re.search(r"proxy-([0-9]+)\.service", os.path.basename(sf))
        if m_svc_port:
            pnum = m_svc_port.group(1)
            is_ssl = ":ssl" in exec_cmd or "--cert=" in exec_cmd
            entry = f"{pnum}:ssl" if is_ssl else pnum
            if entry not in found_active and entry not in found_disabled:
                found_active.append(entry)

        m_buf = re.search(r"--buffer-size[= ]([0-9]+)", exec_cmd)
        if m_buf:
            config["buffer_size"] = int(m_buf.group(1))

        m_resp = re.search(r"--response[= ]([^\s]+)", exec_cmd)
        if m_resp:
            config["response"] = m_resp.group(1).strip()

        m_idle = re.search(r"--idle-timeout[= ]([0-9]+)", exec_cmd)
        if m_idle:
            config["idle_timeout"] = int(m_idle.group(1))
        m_write = re.search(r"--write-timeout[= ]([0-9]+)", exec_cmd)
        if m_write:
            config["write_timeout"] = int(m_write.group(1))

        m_max = re.search(r"--max-connections[= ]([0-9]+)", exec_cmd)
        if m_max:
            config["max_connections"] = int(m_max.group(1))

        m_ll = re.search(r"--log-level[= ]([a-zA-Z]+)", exec_cmd)
        if m_ll:
            config["log_level"] = m_ll.group(1).lower()
        m_lf = re.search(r"--log-file[= ]([^\s]+)", exec_cmd)
        if m_lf:
            config["log_file"] = m_lf.group(1)

        if "--cert-internal=false" in exec_cmd:
            config["cert_internal"] = False
        elif "--cert-internal" in exec_cmd:
            config["cert_internal"] = True

        m_cert = re.search(r"--cert[= ]([^\s]+)", exec_cmd)
        if m_cert:
            config["cert"] = m_cert.group(1)
            if "--cert-internal" not in exec_cmd:
                config["cert_internal"] = False

        if "--display-banner=false" in exec_cmd:
            config["display_banner"] = False

        m_sp = re.search(r"--ssh-port[= ]([0-9]+)", exec_cmd)
        if m_sp:
            config["ssh"]["port"] = int(m_sp.group(1))

        if "--btun-enable=false" in exec_cmd:
            config["btun"]["enable"] = False
        elif "--btun-enable" in exec_cmd:
            config["btun"]["enable"] = True
        m_tun = re.search(r"--btun-tun[= ]([^\s]+)", exec_cmd)
        if m_tun:
            config["btun"]["tun"] = m_tun.group(1)
        m_sub = re.search(r"--btun-subnet[= ]([^\s]+)", exec_cmd)
        if m_sub:
            config["btun"]["subnet"] = m_sub.group(1)
        m_sub6 = re.search(r"--btun-subnet6[= ]([^\s]*)", exec_cmd)
        if m_sub6:
            config["btun"]["subnet6"] = m_sub6.group(1)
        m_udp = re.search(r"--btun-udp-port[= ]([0-9]+)", exec_cmd)
        if m_udp:
            config["btun"]["udp_port"] = int(m_udp.group(1))

        if "--multistatus=false" in exec_cmd or "--multi-status=false" in exec_cmd:
            config["multistatus"] = False
        elif re.search(r"--multi-?status(?:=true)?(?=\s|$)", exec_cmd):
            config["multistatus"] = True
        for m_ms in re.finditer(r"--(?:sshplus-)?multistatus-ports[= ]([^\s]*)", exec_cmd):
            config["multistatus_ports"] = m_ms.group(1).strip()

        if "--xray-enable=false" in exec_cmd:
            config["xray"]["enable"] = False
        elif re.search(r"--xray-enable(?:=true)?(?=\s|$)", exec_cmd):
            config["xray"]["enable"] = True
        if "--xray-h3=false" in exec_cmd:
            config["xray"]["h3"] = False
        elif re.search(r"--xray-h3(?:=true)?(?=\s|$)", exec_cmd):
            config["xray"]["h3"] = True
        if "--xray-kcp-tls=false" in exec_cmd:
            config["xray"]["kcp_tls"] = False
        elif re.search(r"--xray-kcp-tls(?:=true)?(?=\s|$)", exec_cmd):
            config["xray"]["kcp_tls"] = True
        if "--xray-sync-passwd=false" in exec_cmd:
            config["xray"]["sync_passwd"] = False
        elif re.search(r"--xray-sync-passwd(?:=true)?(?=\s|$)", exec_cmd):
            config["xray"]["sync_passwd"] = True
        if "--xray-legacy=false" in exec_cmd:
            config["xray"]["legacy"]["enable"] = False
        elif re.search(r"--xray-legacy(?:=true)?(?=\s|$)", exec_cmd):
            config["xray"]["legacy"]["enable"] = True
        m_xlc = re.search(r"--xray-legacy-config[= ]([^\s]+)", exec_cmd)
        if m_xlc:
            config["xray"]["legacy"]["config_file"] = m_xlc.group(1).strip()

        xray_str_flags = {
            "--xray-path": "path",
            "--xray-ws-path": "ws_path",
            "--xray-splithttp-path": "splithttp_path",
            "--xray-httpupgrade-path": "httpupgrade_path",
            "--xray-splithttp-config": "splithttp_config",
            "--xray-grpc-service": "grpc_service",
            "--xray-h3-config": "h3_config",
            "--xray-udp-listen": "udp_listen",
            "--xray-tcp-finalmask-listen": "tcp_finalmask_listen",
            "--xray-tcp-finalmask-config": "tcp_finalmask_config",
            "--xray-kcp-listen": "kcp_listen",
            "--xray-kcp-cert": "kcp_cert_file",
            "--xray-kcp-key": "kcp_key_file",
            "--xray-kcp-config": "kcp_config",
            "--xray-hysteria-listen": "hysteria_listen",
            "--xray-hysteria-config": "hysteria_config",
            "--xray-udp-finalmask-config": "udp_finalmask_config",
            "--xray-ss2022-listen": "ss2022_listen",
            "--xray-ss2022-method": "ss2022_method",
            "--xray-ss2022-master-key": "ss2022_master_key",
            "--xray-masque-listen": "masque_listen",
            "--xray-masque-subnet": "masque_subnet",
            "--xray-masque-path": "masque_path",
            "--xray-wireguard-config": "wireguard_config",
            "--xray-xdrive-config": "xdrive_config",
            "--xray-native-config": "native_config",
            "--xray-traffic-usage-file": "traffic_usage_file",
        }
        for flag_name, json_key in xray_str_flags.items():
            m_xf = re.search(re.escape(flag_name) + r"[= ]([^\s]+)", exec_cmd)
            if m_xf:
                config["xray"][json_key] = m_xf.group(1).strip()
        m_xpr = re.search(r"--xray-protocols[= ]([^\s]+)", exec_cmd)
        if m_xpr:
            config["xray"]["protocols"] = [x.strip() for x in m_xpr.group(1).split(",") if x.strip()]
            has_new_xray_schema = True
        m_xtr = re.search(r"--xray-transports[= ]([^\s]+)", exec_cmd)
        if m_xtr:
            config["xray"]["transports"] = [x.strip() for x in m_xtr.group(1).split(",") if x.strip()]
            has_new_xray_schema = True

        if "--ssh-internal=false" in exec_cmd:
            config["ssh"]["internal"] = False
        elif "--ssh-internal" in exec_cmd:
            config["ssh"]["internal"] = True
        m_si = re.search(r"--ssh-internal-port[= ]([0-9]+)", exec_cmd)
        if m_si:
            config["ssh"]["internal_port"] = int(m_si.group(1))

        m_lim = re.search(r"--default-user-limit[= ]([0-9]+)", exec_cmd)
        if m_lim:
            config["limits"]["default_user_limit"] = int(m_lim.group(1))
        m_exp = re.search(r"--expire-check-interval[= ]([^\s]+)", exec_cmd)
        if m_exp:
            config["limits"]["expire_check_interval"] = m_exp.group(1)

conf_dir = "/etc/proxy/conf.d"
if os.path.isdir(conf_dir):
    for cfile in sorted(glob.glob(os.path.join(conf_dir, "proxy-*.conf"))):
        try:
            kv = {}
            with open(cfile, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if line and not line.startswith("#") and "=" in line:
                        k, v = line.split("=", 1)
                        kv[k.strip()] = v.strip()
            p_val = kv.get("PORT")
            if not p_val:
                m_fn = re.search(r"proxy-([0-9]+)\.conf", os.path.basename(cfile))
                if m_fn:
                    p_val = m_fn.group(1)
            if p_val:
                is_ssl = kv.get("SSL_ENABLED", "false").lower() == "true"
                entry = f"{p_val}:ssl" if is_ssl else str(p_val)
                is_en = kv.get("ENABLED", "true").lower() != "false"
                if is_en:
                    if entry not in found_active:
                        found_active.append(entry)
                else:
                    if entry not in found_disabled:
                        found_disabled.append(entry)
            if kv.get("HTTP_RESPONSE") and config["response"] == "VeltrixProxy":
                config["response"] = kv["HTTP_RESPONSE"]
            if kv.get("BUFFER_SIZE") and config["buffer_size"] == 32768:
                try:
                    config["buffer_size"] = int(kv["BUFFER_SIZE"])
                except ValueError:
                    pass
        except Exception:
            pass

seen = set()
cleaned_active = []
for p in found_active:
    p_str = str(p).strip()
    p_num = p_str.split(":")[0]
    if p_num not in seen:
        seen.add(p_num)
        cleaned_active.append(p_str)

cleaned_disabled = []
for p in found_disabled:
    p_str = str(p).strip()
    p_num = p_str.split(":")[0]
    if p_num not in seen:
        seen.add(p_num)
        cleaned_disabled.append(p_str)

config["ports"] = cleaned_active
config["disabled_ports"] = cleaned_disabled

if "limits" in config and isinstance(config["limits"], dict):
    config["limits"].pop("kill_expired", None)
if "kill_expired" in config:
    config.pop("kill_expired", None)
if not config.get("log_file"):
    config["log_file"] = "/var/log/proxy/proxy.log"
if "udpgw" not in config or not isinstance(config.get("udpgw"), dict):
    config["udpgw"] = {"internal": True, "port_min": 7100, "port_max": 7900}
else:
    config["udpgw"]["internal"] = True
    if not isinstance(config["udpgw"].get("port_min"), int) or int(config["udpgw"].get("port_min") or 0) <= 0:
        config["udpgw"]["port_min"] = 7100
    if not isinstance(config["udpgw"].get("port_max"), int) or int(config["udpgw"].get("port_max") or 0) <= 0:
        config["udpgw"]["port_max"] = 7900

if "ssh" not in config or not isinstance(config.get("ssh"), dict):
    config["ssh"] = {}
if "banner_enable" not in config["ssh"]:
    config["ssh"]["banner_enable"] = True
if "banner_file" not in config["ssh"]:
    config["ssh"]["banner_file"] = "/etc/bannerssh"

hcr_defaults = {
    "enable": True,
    "target": "",
    "transport": "auto",
    "tls_cert": "",
    "tls_key": "",
    "tls_internal": True,
    "max_sessions": 128,
    "max_source_sessions": 128,
    "max_connections": 2048,
    "poll_timeout": 8,
    "idle": 120,
    "max_download_frame": 6144,
    "max_replay_bytes": 8388608,
    "session_stats_interval": 10,
}
if "hcr" not in config or not isinstance(config.get("hcr"), dict):
    config["hcr"] = dict(hcr_defaults)
else:
    for k, v in hcr_defaults.items():
        if k not in config["hcr"]:
            config["hcr"][k] = v
    if not str(config["hcr"].get("transport") or "").strip():
        config["hcr"]["transport"] = "auto"

xray_defaults = {
    "enable": True,
    "path": "/vtxray",
    "ws_path": "",
    "splithttp_path": "",
    "httpupgrade_path": "",
    "splithttp_config": "",
    "protocols": list(full_protocols),
    "transports": list(full_transports),
    "grpc_service": "vtxray",
    "h3": True,
    "h3_config": "",
    "udp_listen": "",
    "tcp_finalmask_listen": "",
    "tcp_finalmask_config": "",
    "kcp_listen": "",
    "kcp_tls": False,
    "kcp_cert_file": "",
    "kcp_key_file": "",
    "kcp_config": "",
    "hysteria_listen": "",
    "hysteria_config": "",
    "udp_finalmask_config": "",
    "ss2022_listen": "",
    "ss2022_method": "2022-blake3-aes-128-gcm",
    "ss2022_master_key": "",
    "masque_listen": "",
    "masque_subnet": "10.13.0.1/24",
    "masque_path": "/.well-known/masque/ip/*/*/",
    "wireguard_config": "",
    "xdrive_config": "",
    "native_config": "",
    "sync_passwd": False,
    "traffic_usage_file": "/var/lib/vtproxy/xray-traffic-usage.json",
    "tls": {
        "inherit_port": True,
        "cert_file": "",
        "key_file": "",
        "cert_internal": True,
    },
    "legacy": {
        "enable": True,
        "config_file": legacy_path,
    },
}
if "xray" not in config or not isinstance(config.get("xray"), dict):
    config["xray"] = dict(xray_defaults)
else:
    for k, v in xray_defaults.items():
        if k not in config["xray"]:
            config["xray"][k] = v
    if not str(config["xray"].get("path") or "").strip():
        config["xray"]["path"] = "/vtxray"
    if not str(config["xray"].get("grpc_service") or "").strip():
        config["xray"]["grpc_service"] = "vtxray"
    if not str(config["xray"].get("ss2022_method") or "").strip():
        config["xray"]["ss2022_method"] = "2022-blake3-aes-128-gcm"
    if not str(config["xray"].get("masque_subnet") or "").strip():
        config["xray"]["masque_subnet"] = "10.13.0.1/24"
    if not str(config["xray"].get("masque_path") or "").strip():
        config["xray"]["masque_path"] = "/.well-known/masque/ip/*/*/"
    if not str(config["xray"].get("traffic_usage_file") or "").strip():
        config["xray"]["traffic_usage_file"] = "/var/lib/vtproxy/xray-traffic-usage.json"
    if not isinstance(config["xray"].get("protocols"), list) or not config["xray"].get("protocols"):
        config["xray"]["protocols"] = list(full_protocols)
    elif not has_new_xray_schema and set(config["xray"]["protocols"]) in ({"vless", "vmess"}, {"vless", "vmess", "trojan"}):
        config["xray"]["protocols"] = list(full_protocols)
    if not isinstance(config["xray"].get("transports"), list) or not config["xray"].get("transports"):
        config["xray"]["transports"] = list(full_transports)
    elif not has_new_xray_schema and set(config["xray"]["transports"]) in ({"ws", "splithttp"}, {"ws", "xhttp"}, {"ws", "splithttp", "httpupgrade", "grpc", "tcp"}):
        config["xray"]["transports"] = list(full_transports)
    if any(str(config["xray"].get(fk) or "").strip() for fk in ("ss2022_listen", "masque_listen", "wireguard_config", "xdrive_config")):
        config["xray"]["sync_passwd"] = True
    elif config["xray"].get("sync_passwd") is True and not str(config["xray"].get("native_config") or "").strip():
        config["xray"]["sync_passwd"] = False
    if "tls" not in config["xray"] or not isinstance(config["xray"].get("tls"), dict):
        config["xray"]["tls"] = dict(xray_defaults["tls"])
    if "legacy" not in config["xray"] or not isinstance(config["xray"].get("legacy"), dict):
        config["xray"]["legacy"] = dict(xray_defaults["legacy"])
    else:
        if "enable" not in config["xray"]["legacy"]:
            config["xray"]["legacy"]["enable"] = True
        current = str(config["xray"]["legacy"].get("config_file") or "").strip()
        if not current:
            config["xray"]["legacy"]["config_file"] = legacy_path
        elif current != legacy_path and current in ("/etc/xray/config.json", "/usr/local/etc/xray/config.json") and os.path.isfile(legacy_path):
            config["xray"]["legacy"]["config_file"] = legacy_path

os.makedirs("/var/log/proxy", exist_ok=True)
os.makedirs("/var/lib/vtproxy", exist_ok=True)
os.makedirs(os.path.dirname(json_path), exist_ok=True)
temp_path = json_path + ".tmp"
with open(temp_path, "w", encoding="utf-8") as f:
    json.dump(config, f, indent=2, ensure_ascii=False)
    f.write("\n")
if os.path.exists(json_path):
    os.replace(temp_path, json_path)
else:
    os.rename(temp_path, json_path)
' "$token" 2>/dev/null || true

  run_privileged mkdir -p "$PROXY_LOG_DIR" 2>/dev/null || true
  if [[ -f "$PROXY_JSON_FILE" ]]; then
    if grep -qE '"log_file"[[:space:]]*:[[:space:]]*""' "$PROXY_JSON_FILE" 2>/dev/null; then
      safe_sed_inplace "$PROXY_JSON_FILE" 's|"log_file"[[:space:]]*:[[:space:]]*""|"log_file": "/var/log/proxy/proxy.log"|g' || true
    fi
  fi

  normalize_dnstt_config || return 1
  log_success "Migração de configurações para '/etc/proxyvt/config.json' concluída!"
}

generate_standalone_unified_service() {
  local token proxy_bin
  token="$PROXY_TOKEN"
  [[ -z "$token" ]] && token=$(load_saved_proxy_token || true)

  proxy_bin="/usr/local/bin/proxy-server"
  [[ -x "$proxy_bin" ]] || proxy_bin="/usr/local/bin/proxy"
  [[ -x "$proxy_bin" ]] || return 0

  ensure_proxy_json_config "$token"
  run_privileged mkdir -p "/var/log/proxy" "$PROXY_JSON_DIR" 2>/dev/null || true

  local gomemlimit
  gomemlimit=$(calculate_dynamic_gomemlimit 2>/dev/null || echo "620MiB")

  cat <<EOF | run_privileged tee "/etc/systemd/system/vtproxy.service" >/dev/null
[Unit]
Description=VTProxy Unified Proxy Server
After=network.target

[Service]
Environment="GOMEMLIMIT=${gomemlimit}"
Environment="GOGC=100"
ExecStartPre=-/bin/mkdir -p /var/log/proxy /var/lib/vtproxy
ExecStartPre=-/usr/local/bin/vt-iptables
ExecStart=$proxy_bin --config /etc/proxyvt/config.json
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  run_privileged systemctl daemon-reload || true
  run_privileged systemctl enable vtproxy.service 2>/dev/null || true
}

migrate_legacy_proxy_services() {
  if ! has_systemd; then
    return 0
  fi

  local legacy_files=() service_file port
  for service_file in /etc/systemd/system/proxy-*.service; do
    [[ -f "$service_file" ]] || continue
    port=$(basename "$service_file" .service | sed -n 's/^proxy-\([0-9]\+\)$/\1/p')
    [[ -n "$port" ]] && legacy_files+=("$service_file")
  done

  # Executa sempre a migracao inteligente para /etc/proxyvt/config.json
  migrate_flags_to_json_config

  if [[ ${#legacy_files[@]} -gt 0 ]]; then
    log_info "Detectados ${#legacy_files[@]} serviço(s) proxy legados (separados por porta)."
    log_info "Desativando e limpando units legadas..."
    for service_file in "${legacy_files[@]}"; do
      port=$(basename "$service_file" .service | sed -n 's/^proxy-\([0-9]\+\)$/\1/p')
      [[ -z "$port" ]] && continue
      run_privileged systemctl stop "proxy-$port.service" 2>/dev/null || true
      run_privileged systemctl disable "proxy-$port.service" 2>/dev/null || true
      run_privileged rm -f "$service_file"
    done
  fi

  run_privileged systemctl daemon-reload || true

  if [[ -x "/usr/local/bin/vt" ]]; then
    /usr/local/bin/vt --migrate >/dev/null 2>&1 || true
  fi

  generate_standalone_unified_service

  log_info "Migração concluída com sucesso! Serviço 'vtproxy.service' configurado via JSON."
}

refresh_existing_services() {
  local proxy_token

  if ! should_manage_services; then
    return 0
  fi

  log_info "Atualizando serviços systemd existentes..."

  # Migração inteligente de serviços legados proxy-*.service para vtproxy.service
  migrate_legacy_proxy_services

  proxy_token="$PROXY_TOKEN"
  if [[ -z "$proxy_token" ]]; then
    proxy_token=$(load_saved_proxy_token || true)
  fi

  sync_proxy_service_executables
  strip_legacy_proxy_flags
  [[ -n "$proxy_token" ]] && sync_proxy_service_tokens "$proxy_token"
  # Sempre migra BadVPN legado → udpgw interno no JSON
  disable_and_remove_legacy_udpgw
  ensure_service_limit_nofile
  ensure_proxy_service_iptables

  if [[ -x "/usr/local/bin/vt" ]]; then
    /usr/local/bin/vt --migrate >/dev/null 2>&1 || true
  fi

  if has_systemd; then
    run_privileged systemctl daemon-reload || log_warn "Falha ao recarregar systemd"
  fi
}

should_manage_services() {
  [[ "$MODE" == "update" || "$MODE" == "reinstall" ]] && return 0
  has_prior_installation
}

report_existing_services() {
  local proxy_services=() count=0

  if ! should_manage_services; then
    return 0
  fi

  log_info "Instalação prévia detectada — serviços serão sincronizados após a atualização."

  mapfile -t proxy_services < <(list_proxy_services)
  count=${#proxy_services[@]}

  if [[ $count -gt 0 ]]; then
    log_info "Serviço(s) proxy existente(s) detectado(s): ${proxy_services[*]}"
  elif has_active_proxy_process; then
    log_warn "Processo proxy ativo detectado — reinicie manualmente se não houver unit systemd."
  fi

  if has_udpgw_service || [[ ${#ACTIVE_UDPGW_SERVICES[@]} -gt 0 ]] || [[ "$ACTIVE_UDPGW" == true ]]; then
    log_info "BadVPN/UDPGW externo detectado — será removido automaticamente (motor interno no proxy)."
  fi
}

set_limit_entry() {
  local file="$1"
  local domain="$2"
  local type="$3"
  local item="$4"
  local val="$5"

  [[ -f "$file" ]] || return 0

  local pattern="^[[:space:]]*${domain//\*/\\*}[[:space:]]+${type}[[:space:]]+${item}[[:space:]]+"
  local current_line
  current_line=$(grep -E "$pattern" "$file" 2>/dev/null | tail -n1 || true)

  if [[ -n "$current_line" ]]; then
    local current_val
    current_val=$(echo "$current_line" | awk '{print $4}')
    if [[ "$current_val" == "$val" ]]; then
      return 0
    fi
    local esc_domain="${domain}"
    [[ "$esc_domain" == "*" ]] && esc_domain="\*"
    safe_sed_inplace "$file" -e "s|^([[:space:]]*)${esc_domain}([[:space:]]+)${type}([[:space:]]+)${item}([[:space:]]+)[0-9]+|\1${domain}\2${type}\3${item}\4${val}|g" || true
  else
    printf '%s\t%s\t%s\t%s\n' "$domain" "$type" "$item" "$val" | run_privileged tee -a "$file" >/dev/null
  fi
}

configure_limits() {
  log_info "Configurando limites de arquivos (limits.d / File Descriptors: 65536)..."

  if [[ -d /etc/security ]]; then
    run_privileged mkdir -p /etc/security/limits.d 2>/dev/null || true
    run_privileged rm -f /etc/security/limits.d/99-veltrix-proxy.conf 2>/dev/null || true
    cat << 'EOF' | run_privileged tee /etc/security/limits.d/99-proxy.conf >/dev/null
# VeltrixProxy / VTProxy - File Descriptors & Sockets Limits (65536 conexões)
* soft nofile 65536
* hard nofile 65536
root soft nofile 65536
root hard nofile 65536
EOF
  fi

  if [[ -f /etc/security/limits.conf ]]; then
    set_limit_entry "/etc/security/limits.conf" "*" "soft" "nofile" "65536"
    set_limit_entry "/etc/security/limits.conf" "*" "hard" "nofile" "65536"
    set_limit_entry "/etc/security/limits.conf" "root" "soft" "nofile" "65536"
    set_limit_entry "/etc/security/limits.conf" "root" "hard" "nofile" "65536"
  fi

  if [[ -d /etc/profile.d ]]; then
    echo 'ulimit -n 65536 2>/dev/null || true' | run_privileged tee /etc/profile.d/99-proxy-limits.sh >/dev/null
    run_privileged chmod 644 /etc/profile.d/99-proxy-limits.sh 2>/dev/null || true
  fi

  ulimit -n 65536 2>/dev/null || true
  log_success "Limites de File Descriptors configurados (65536)."
}

configure_sysctl() {
  log_info "Otimizando parâmetros de Kernel e Rede (TCP / BBR / sysctl)..."
  local sysctl_conf="/etc/sysctl.d/99-proxy.conf"

  run_privileged rm -f /etc/sysctl.d/99-vtproxy.conf /etc/sysctl.d/99-veltrix-proxy.conf /etc/sysctl.d/zz-custom-network.conf 2>/dev/null || true
  run_privileged mkdir -p /etc/sysctl.d 2>/dev/null || true

  if [[ -f /etc/sysctl.conf ]]; then
    safe_sed_inplace "/etc/sysctl.conf" -e '/^(net\.core\.(somaxconn|rmem_max|wmem_max|rmem_default|wmem_default|netdev_max_backlog|default_qdisc)|net\.ipv4\.(tcp_tw_reuse|tcp_fin_timeout|tcp_max_tw_buckets|ip_local_port_range|tcp_max_syn_backlog|tcp_slow_start_after_idle|tcp_fastopen|tcp_rmem|tcp_wmem|tcp_congestion_control|tcp_keepalive_time|tcp_keepalive_intvl|tcp_keepalive_probes)|vm\.swappiness)/d' || true
  fi

  cat << 'EOF' | run_privileged tee "$sysctl_conf" >/dev/null
# VTProxy / VeltrixProxy Network & Kernel Optimizations
net.ipv4.ip_forward = 1

# === 1. Reciclagem Rápida de Sockets e Anti-Ghosting ===
# Permite reusar portas em TIME_WAIT de forma segura sem colisão
net.ipv4.tcp_tw_reuse = 1
# Reduz o tempo de vida de conexões mortas de 60s para 15s (libera RAM 4x mais rápido)
net.ipv4.tcp_fin_timeout = 15
# Limite seguro de sockets em TIME_WAIT na memória (ocupa no máximo ~30 MB)
net.ipv4.tcp_max_tw_buckets = 131072
# Reduz keepalive de 7200s (2h) para 300s (5min) para limpar conexões fantasmas de redes móveis
net.ipv4.tcp_keepalive_time = 300
net.ipv4.tcp_keepalive_intvl = 15
net.ipv4.tcp_keepalive_probes = 5

# === 2. Expansão de Portas Locais ===
# Libera mais de 55.000 portas para conectar ao OpenSSH, V2Ray e OpenVPN locais
net.ipv4.ip_local_port_range = 10240 65535

# === 3. Filas de Conexão de Alta Concorrência (Suporta até 65k conexões simultâneas) ===
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 65535

# === 4. Desempenho e Latência ===
# Não reseta a janela de velocidade para o mínimo após pequenas pausas
net.ipv4.tcp_slow_start_after_idle = 0
# Acelera o handshake inicial
net.ipv4.tcp_fastopen = 3

# === 5. Gerenciamento de Memória / Swap ===
# Prioriza o uso da RAM ao máximo antes de utilizar o disco swap
vm.swappiness = 10

# === 6. Auto-Tuning de Memória Seguro (Mínimo Leve, Escala se Precisar) ===
# O socket inicia leve (4KB a 64KB) e só cresce até 8MB se o cliente tiver muita banda
net.core.rmem_default = 65536
net.core.wmem_default = 65536
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.ipv4.tcp_rmem = 4096 87380 8388608
net.ipv4.tcp_wmem = 4096 65536 8388608

# === 7. Algoritmo BBR do Google (Mais velocidade em conexões móveis 4G/5G) ===
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

  run_privileged modprobe tcp_bbr 2>/dev/null || true
  run_privileged modprobe sch_fq 2>/dev/null || true

  local keys=(
    "net.ipv4.ip_forward=1"
    "net.ipv4.tcp_tw_reuse=1"
    "net.ipv4.tcp_fin_timeout=15"
    "net.ipv4.tcp_max_tw_buckets=131072"
    "net.ipv4.tcp_keepalive_time=300"
    "net.ipv4.tcp_keepalive_intvl=15"
    "net.ipv4.tcp_keepalive_probes=5"
    "net.ipv4.ip_local_port_range=10240 65535"
    "net.core.somaxconn=65535"
    "net.ipv4.tcp_max_syn_backlog=65535"
    "net.core.netdev_max_backlog=65535"
    "net.ipv4.tcp_slow_start_after_idle=0"
    "net.ipv4.tcp_fastopen=3"
    "vm.swappiness=10"
    "net.core.rmem_default=65536"
    "net.core.wmem_default=65536"
    "net.core.rmem_max=8388608"
    "net.core.wmem_max=8388608"
    "net.ipv4.tcp_rmem=4096 87380 8388608"
    "net.ipv4.tcp_wmem=4096 65536 8388608"
    "net.core.default_qdisc=fq"
    "net.ipv4.tcp_congestion_control=bbr"
  )

  for kv in "${keys[@]}"; do
    run_privileged sysctl -w "$kv" >/dev/null 2>&1 || true
  done

  run_privileged sysctl -p "$sysctl_conf" >/dev/null 2>&1 || true
  run_privileged sysctl --system >/dev/null 2>&1 || true

  local active_cc
  active_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "bbr")
  log_success "Otimizações de Kernel aplicadas (Algoritmo TCP ativo: ${active_cc})."
}

configure_locale_tuning() {
  if [[ -d /etc/profile.d ]]; then
    cat << 'EOF' | run_privileged tee /etc/profile.d/99-utf8.sh >/dev/null
export LANG="C.UTF-8"
export LC_ALL="C.UTF-8"
export LC_CTYPE="C.UTF-8"
EOF
    run_privileged chmod 644 /etc/profile.d/99-utf8.sh 2>/dev/null || true
  fi

  if [[ -f /etc/bash.bashrc ]] && ! grep -q "LANG=C.UTF-8" /etc/bash.bashrc 2>/dev/null; then
    echo 'export LANG="C.UTF-8" LC_ALL="C.UTF-8"' | run_privileged tee -a /etc/bash.bashrc >/dev/null || true
  fi

  if [[ -f /etc/environment ]] && ! grep -q "LANG=" /etc/environment 2>/dev/null; then
    echo 'LANG="C.UTF-8"' | run_privileged tee -a /etc/environment >/dev/null || true
  fi

  export LANG="C.UTF-8"
  export LC_ALL="C.UTF-8"
  export LC_CTYPE="C.UTF-8"
  log_success "Configuração global de locale UTF-8 aplicada (C.UTF-8)."
}

remove_ssh_tuning() {
  run_privileged rm -f /etc/ssh/sshd_config.d/99-proxy.conf \
                       /etc/ssh/sshd_config.d/99-vtproxy.conf \
                       /etc/ssh/sshd_config.d/99-veltrix-proxy.conf \
                       /etc/systemd/system/ssh.service.d/99-proxy-limits.conf \
                       /etc/systemd/system/sshd.service.d/99-proxy-limits.conf \
                       /etc/systemd/system/ssh.service.d/99-limits.conf \
                       /etc/systemd/system/sshd.service.d/99-limits.conf 2>/dev/null || true
  run_privileged rmdir /etc/systemd/system/ssh.service.d /etc/systemd/system/sshd.service.d 2>/dev/null || true

  if command -v sshd >/dev/null 2>&1 && sshd -t >/dev/null 2>&1; then
    has_systemd && run_privileged systemctl daemon-reload >/dev/null 2>&1 || true
    run_privileged systemctl reload ssh >/dev/null 2>&1 || run_privileged systemctl reload sshd >/dev/null 2>&1 || run_privileged service ssh reload >/dev/null 2>&1 || run_privileged service sshd reload >/dev/null 2>&1 || true
  fi
}

install_vt_iptables_script() {
  local target="/usr/local/bin/vt-iptables"
  cat << 'EOF' | run_privileged tee "$target" >/dev/null
#!/usr/bin/env bash
# ==============================================================================
# VTProxy / VeltrixProxy - Auto-configurador inteligente de iptables para BTUN
# ==============================================================================
set -u

TUN_SUBNET="${BTUN_SUBNET:-}"
if [[ -z "$TUN_SUBNET" && -f "/etc/proxyvt/config.json" ]]; then
  TUN_SUBNET=$(grep -oE '"subnet"[[:space:]]*:[[:space:]]*"[^"]+"' /etc/proxyvt/config.json 2>/dev/null | head -n1 | cut -d'"' -f4 || true)
fi
TUN_SUBNET="${TUN_SUBNET:-10.77.0.0/16}"

# Carregar modulos de rede e NAT do kernel se disponiveis
for mod in ip_tables iptable_filter iptable_nat iptable_mangle nf_nat nf_conntrack xt_conntrack xt_state xt_MASQUERADE xt_tcp_flags xt_TCPMSS; do
  modprobe "$mod" 2>/dev/null || true
done

detect_tun_interface() {
  local iface=""
  # 1. Procura interface btun ativa
  iface=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -E '^btun[0-9]*' | head -n1)
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  # 2. Procura configuracao tun no /etc/proxyvt/config.json
  if [[ -f "/etc/proxyvt/config.json" ]]; then
    iface=$(grep -oE '"tun"[[:space:]]*:[[:space:]]*"[^"]+"' /etc/proxyvt/config.json 2>/dev/null | head -n1 | cut -d'"' -f4 || true)
    if [[ -n "$iface" ]]; then
      echo "$iface"
      return 0
    fi
  fi

  # 3. Procura flag --btun-tun nos servicos systemd legados
  for svc in /etc/systemd/system/vtproxy.service /etc/systemd/system/proxy-*.service; do
    [[ -f "$svc" ]] || continue
    iface=$(grep -oE '--btun-tun[= ][^ ]+' "$svc" 2>/dev/null | tr '=' ' ' | awk '{print $2}' | head -n1)
    if [[ -n "$iface" ]]; then
      echo "$iface"
      return 0
    fi
  done

  # 4. Procura interface com IP na faixa 10.77.
  iface=$(ip -4 addr show 2>/dev/null | grep -B2 '10\.77\.' | awk -F': ' '/^[0-9]+: / {print $2}' | head -n1)
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  # 5. Fallback padrao oficial
  echo "btun0"
}

detect_wan_interface() {
  local iface=""
  # 1. Rota padrao IPv4 (captura dinamicamente o campo apos 'dev')
  iface=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  # 2. Sondagem de rota publica (8.8.8.8)
  iface=$(ip route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  # 3. Rota padrao IPv6
  iface=$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  # 4. Primeira interface fisica ativa que nao seja loopback/virtual/tun
  iface=$(ip -o link show up 2>/dev/null | awk -F': ' '{print $2}' | grep -vE '^(lo|btun|tun|tap|docker|veth|br-|wg|virbr)' | head -n1)
  if [[ -n "$iface" ]]; then
    echo "$iface"
    return 0
  fi

  echo "eth0"
}

persist_rules() {
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save >/dev/null 2>&1 || true
  fi
  mkdir -p /etc/iptables 2>/dev/null || true
  if command -v iptables-save >/dev/null 2>&1; then
    iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    if [[ -d /etc/sysconfig ]]; then
      iptables-save > /etc/sysconfig/iptables 2>/dev/null || true
    fi
  fi
}

TUN_IFACE=$(detect_tun_interface)
WAN_IFACE=$(detect_wan_interface)

echo "[VT-IPTABLES] Configurando roteamento: TUN=$TUN_IFACE | WAN=$WAN_IFACE | Subnet=$TUN_SUBNET"

# 1. Habilitar encaminhamento de pacotes IPv4 no Kernel
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

if ! command -v iptables >/dev/null 2>&1; then
  echo "[VT-IPTABLES] Aviso: comando iptables nao encontrado." >&2
  exit 0
fi

# Deteccao do modulo de conexao: prefere conntrack moderno, fallback para state
state_match="-m conntrack --ctstate RELATED,ESTABLISHED"
if ! iptables -m conntrack --help >/dev/null 2>&1; then
  state_match="-m state --state RELATED,ESTABLISHED"
fi

err_count=0

# 2. NAT (MASQUERADE)
if [[ -n "$WAN_IFACE" ]]; then
  iptables -t nat -C POSTROUTING -s "$TUN_SUBNET" -o "$WAN_IFACE" -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -s "$TUN_SUBNET" -o "$WAN_IFACE" -j MASQUERADE 2>/dev/null || ((err_count++))
fi

iptables -t nat -C POSTROUTING -s "$TUN_SUBNET" ! -o "$TUN_IFACE" -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s "$TUN_SUBNET" ! -o "$TUN_IFACE" -j MASQUERADE 2>/dev/null || ((err_count++))

# 3. FORWARD - Inserir no inicio para ter prioridade sobre regras DROP (ex: Docker, UFW)
iptables -C FORWARD -s "$TUN_SUBNET" -j ACCEPT 2>/dev/null || \
  iptables -I FORWARD 1 -s "$TUN_SUBNET" -j ACCEPT 2>/dev/null || ((err_count++))

iptables -C FORWARD -d "$TUN_SUBNET" $state_match -j ACCEPT 2>/dev/null || \
  iptables -I FORWARD 2 -d "$TUN_SUBNET" $state_match -j ACCEPT 2>/dev/null || ((err_count++))

# 4. FORWARD - Interface TUN
if [[ -n "$TUN_IFACE" ]]; then
  iptables -C FORWARD -i "$TUN_IFACE" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -i "$TUN_IFACE" -j ACCEPT 2>/dev/null || ((err_count++))

  iptables -C FORWARD -o "$TUN_IFACE" -j ACCEPT 2>/dev/null || \
    iptables -A FORWARD -o "$TUN_IFACE" -j ACCEPT 2>/dev/null || ((err_count++))

  if [[ -n "$WAN_IFACE" ]]; then
    iptables -C FORWARD -i "$TUN_IFACE" -o "$WAN_IFACE" -j ACCEPT 2>/dev/null || \
      iptables -A FORWARD -i "$TUN_IFACE" -o "$WAN_IFACE" -j ACCEPT 2>/dev/null || ((err_count++))

    iptables -C FORWARD -i "$WAN_IFACE" -o "$TUN_IFACE" $state_match -j ACCEPT 2>/dev/null || \
      iptables -A FORWARD -i "$WAN_IFACE" -o "$TUN_IFACE" $state_match -j ACCEPT 2>/dev/null || ((err_count++))
  fi
fi

# 5. TCP MSS Clamping (evita travamento de pacotes grandes / TLS em tunelamento)
iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
  iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true

# 5b. DNSTT UDP 53 NOTRACK (evita esgotar nf_conntrack sob alto QPS DNS)
if [[ -f "/etc/proxyvt/config.json" ]] && command -v python3 >/dev/null 2>&1; then
  DNSTT_PORT53=$(python3 -c '
import json
try:
    c = json.load(open("/etc/proxyvt/config.json"))
    d = c.get("dnstt") or {}
    udp = str(d.get("udp") or ":53").strip()
    if d.get("enable") and (udp == ":53" or udp.endswith(":53")):
        print("1")
except Exception:
    pass
' 2>/dev/null || true)
  if [[ "$DNSTT_PORT53" == "1" ]]; then
    iptables -t raw -C PREROUTING -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || \
      iptables -t raw -I PREROUTING 1 -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
    iptables -t raw -C OUTPUT -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || \
      iptables -t raw -I OUTPUT 1 -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
    if command -v ip6tables >/dev/null 2>&1; then
      ip6tables -t raw -C PREROUTING -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || \
        ip6tables -t raw -I PREROUTING 1 -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
      ip6tables -t raw -C OUTPUT -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || \
        ip6tables -t raw -I OUTPUT 1 -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
    fi
  fi
fi

# 6. Salvar persistencia das regras
persist_rules

if (( err_count > 0 )); then
  echo "[VT-IPTABLES] Aviso: $err_count regra(s) de iptables nao puderam ser aplicadas (verifique permissoes ou suporte no kernel)." >&2
else
  echo "[VT-IPTABLES] Regras de iptables aplicadas com sucesso!"
fi
exit 0
EOF
  run_privileged chmod +x "$target" 2>/dev/null || true
}

configure_btun_iptables() {
  log_info "Configurando regras de iptables para o tunelamento BTUN..."
  install_vt_iptables_script
  run_privileged /usr/local/bin/vt-iptables >/dev/null 2>&1 || true
  log_success "Regras de iptables (NAT / FORWARD / MSS Clamping) configuradas."
}

ensure_proxy_service_iptables() {
  local service_file="/etc/systemd/system/vtproxy.service"
  [[ -f "$service_file" ]] || return 0

  if ! grep -q 'vt-iptables' "$service_file"; then
    safe_sed_inplace "$service_file" -e '/\[Service\]/a ExecStartPre=-/usr/local/bin/vt-iptables' || true
  fi
}

configure_system_tuning() {
  configure_limits
  configure_sysctl
  configure_locale_tuning
  remove_ssh_tuning
  configure_btun_iptables
}

download_and_install_binary() {
  local filename="${RELEASE_BINARY_PREFIX}-${OS_NAME}-${ARCH_NAME}"
  DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${VERSION}/${filename}"

  TMP_DIR=$(mktemp -d)
  cd "$TMP_DIR"

  log_info "Baixando binário proxy: $filename ($VERSION)"
  download_file "$DOWNLOAD_URL" "$filename"
  verify_checksum "$filename"

  log_info "Instalando binário em ${INSTALL_DIR}/${BINARY_NAME}..."
  run_privileged install -m 755 "$filename" "${INSTALL_DIR}/${BINARY_NAME}"
  echo "${VERSION#v}" | run_privileged tee "$VERSION_FILE" >/dev/null

  log_success "Binário proxy instalado: ${INSTALL_DIR}/${BINARY_NAME} ($VERSION)"
}

download_and_install_udpgw_binary() {
  local udpgw_arch filename tag url

  udpgw_arch=$(detect_udpgw_arch)
  filename="udpgw-${OS_NAME}-${udpgw_arch}"
  tag=$(normalize_udpgw_release_tag "$UDPGW_VERSION" || echo "$UDPGW_VERSION")
  url="https://github.com/${UDPGW_REPO}/releases/download/${tag}/${filename}"

  [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] || TMP_DIR=$(mktemp -d)
  cd "$TMP_DIR"

  log_info "Baixando binário udpgw: $filename (${tag})"
  log_info "URL: $url"
  download_file "$url" "$filename"
  verify_udpgw_checksum "$filename" "$tag"

  log_info "Instalando binário em ${INSTALL_DIR}/${UDPGW_BINARY_NAME}..."
  run_privileged install -m 755 "$filename" "${INSTALL_DIR}/${UDPGW_BINARY_NAME}"
  INSTALLED_UDPGW_VERSION="${tag#v}"
  echo "$INSTALLED_UDPGW_VERSION" | run_privileged tee "$UDPGW_VERSION_FILE" >/dev/null

  log_success "Binário udpgw instalado: ${INSTALL_DIR}/${UDPGW_BINARY_NAME} (${tag})"
}

install_menu_script() {
  if [[ "$BINARY_ONLY" == true ]]; then
    log_info "Pulando instalação do menu (--binary-only)."
    return 0
  fi

  [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] || TMP_DIR=$(mktemp -d)

  local menu_dest="${INSTALL_DIR}/${MENU_NAME}"
  local menu_bin_tmp="${TMP_DIR}/vt-bin"
  local go_arch="$ARCH_NAME"
  local menu_bin_url="https://github.com/${REPO}/releases/download/menu-latest/vt-${OS_NAME}-${go_arch}"
  local installed_type=""

  log_info "Verificando binário nativo em Go do menu (menu-latest)..."
  if download_file "$menu_bin_url" "$menu_bin_tmp" 2>/dev/null && [[ -s "$menu_bin_tmp" ]]; then
    if head -c 4 "$menu_bin_tmp" 2>/dev/null | grep -q $'\x7fELF' || file "$menu_bin_tmp" 2>/dev/null | grep -qiE 'ELF|executable'; then
      run_privileged rm -f "$menu_dest"
      run_privileged install -m 755 "$menu_bin_tmp" "$menu_dest"
      installed_type="go"
      local detected_ver=""
      if "$menu_dest" -v 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 >/dev/null; then
        detected_ver=$("$menu_dest" -v 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)
      fi
      [[ -z "$detected_ver" ]] && detected_ver="3.0.0"
      echo "go-v${detected_ver}" | run_privileged tee "$MENU_REV_FILE" >/dev/null
      log_success "Menu nativo em Go instalado com sucesso: ${menu_dest} (v${detected_ver})"
    fi
  fi

  if [[ "$installed_type" != "go" ]]; then
    log_error "Não foi possível baixar ou validar o binário nativo do menu em Go (${menu_bin_url})."
    return 1
  fi

  hash -r 2>/dev/null || true
  if command -v "$MENU_NAME" >/dev/null 2>&1; then
    local resolved
    resolved=$(command -v "$MENU_NAME")
    if [[ "$resolved" != "$menu_dest" ]]; then
      log_warn "Comando '${MENU_NAME}' resolve para ${resolved} (esperado: ${menu_dest}). Ajuste o PATH."
    fi
  fi
}

install_provided_tokens() {
  [[ -z "$PROXY_TOKEN" ]] && return 0

  log_info "Configurando token proxy fornecido pelo instalador..."

  if [[ -n "$PROXY_TOKEN" ]]; then
    run_privileged mkdir -p /etc/vtproxy /etc/proxy /etc/proxyvt
    printf '%s' "$PROXY_TOKEN" | run_privileged tee /etc/vtproxy/proxy.token >/dev/null
    printf '%s' "$PROXY_TOKEN" | run_privileged tee /etc/proxy/token >/dev/null
    chmod 600 /etc/vtproxy/proxy.token /etc/proxy/token 2>/dev/null || true

    if [[ -n "${HOME:-}" ]]; then
      printf '%s' "$PROXY_TOKEN" >"$HOME/.proxy_token"
      chmod 600 "$HOME/.proxy_token" 2>/dev/null || true
    fi

    ensure_proxy_json_config "$PROXY_TOKEN"

    log_success "Token proxy salvo e sincronizado com o config.json."
  fi

  if [[ -n "$INSTALL_IP" ]]; then
    run_privileged mkdir -p /etc/vtproxy
    printf '%s' "$INSTALL_IP" | run_privileged tee /etc/vtproxy/ip >/dev/null
    log_info "IP vinculado registrado: $INSTALL_IP"
  fi
}

print_finish_message() {
  if [[ "${SKIP_HEADER:-false}" == true ]]; then
    log_success "Operação concluída com sucesso! (proxy: $VERSION)"
    return 0
  fi

  clear
  render_step_dashboard

  print_dash_rule
  print_dashboard_center "✅  INSTALAÇÃO CONCLUÍDA COM SUCESSO!" "${GREEN:-\033[0;32m}"
  print_dash_rule
  print_dashboard_item "" "  Versão Proxy:   $VERSION"
  print_dashboard_item "" "  UDPGW:          interno no proxy (faixa configurável)"
  if [[ -n "$INSTALLED_UDPGW_VERSION" ]]; then
    print_dashboard_item "" "  UDPgw externo:  v${INSTALLED_UDPGW_VERSION#v} (opcional)"
  fi
  if [[ "$BINARY_ONLY" == false ]]; then
    local rev="-"
    [[ -f "$MENU_REV_FILE" ]] && rev=$(tr -d '\r\n' <"$MENU_REV_FILE")
    print_dashboard_item "" "  Menu vt:        rev ${rev} (${INSTALL_DIR}/${MENU_NAME})"
  fi
  print_dashboard_item "" "  Serviços:       Sincronizados e Ativos (vtproxy)"
  print_dash_rule
  print_dashboard_center "Execute o menu a qualquer momento com o comando:" "${YELLOW:-\033[1;33m}"
  print_dashboard_center "👉  vt" "${GREEN:-\033[0;32m}"
  print_dash_rule
  print_dashboard_center "Dev: @telks13  │  Telegram: @VeltrixPanelGroup" "${CYAN:-\033[0;36m}"
  print_dash_rule
  echo
}

run_uninstall() {
  if [[ "$ASSUME_YES" != true ]]; then
    echo -e "${RED}⚠️  ATENÇÃO: Ação irreversível!${NC}"
    echo -e "Esta opção removerá completamente o VTProxy, BadVPN/UDPGW, configurações, serviços e dados do sistema."
    echo
    read -r -p "Digite 'REMOVER' para confirmar a desinstalação completa: " confirm
    local upper_confirm
    upper_confirm=$(echo "$confirm" | tr '[:lower:]' '[:upper:]')
    if [[ "$upper_confirm" != "REMOVER" ]]; then
      log_info "Desinstalação cancelada pelo usuário."
      exit 0
    fi
  fi

  echo
  log_info "Iniciando remoção completa do VTProxy e componentes..."

  # 1. Parar e desabilitar serviços systemd
  log_info "1/7 Parando e desabilitando serviços..."
  if has_systemd; then
    run_privileged systemctl stop vtproxy proxy-* udpgw* 2>/dev/null || true
    run_privileged systemctl disable vtproxy proxy-* udpgw* 2>/dev/null || true

    run_privileged rm -f /etc/systemd/system/vtproxy.service \
                         /etc/systemd/system/proxy-*.service \
                         /etc/systemd/system/udpgw.service \
                         /etc/systemd/system/udpgw-*.service \
                         /etc/systemd/system/ssh.service.d/99-proxy-limits.conf \
                         /etc/systemd/system/sshd.service.d/99-proxy-limits.conf \
                         /etc/systemd/system/ssh.service.d/99-limits.conf \
                         /etc/systemd/system/sshd.service.d/99-limits.conf 2>/dev/null || true
    run_privileged rmdir /etc/systemd/system/ssh.service.d /etc/systemd/system/sshd.service.d 2>/dev/null || true
    run_privileged systemctl daemon-reload 2>/dev/null || true
    run_privileged systemctl reset-failed 2>/dev/null || true
  fi

  # 2. Restaurar Kernel, Sysctl e Limits
  log_info "2/7 Restaurando otimizações de kernel, sysctl e limites..."
  run_privileged rm -f /etc/sysctl.d/99-proxy.conf \
                       /etc/sysctl.d/99-vtproxy.conf \
                       /etc/sysctl.d/99-veltrix-proxy.conf \
                       /etc/sysctl.d/zz-custom-network.conf \
                       /etc/security/limits.d/99-proxy.conf \
                       /etc/security/limits.d/99-veltrix-proxy.conf \
                       /etc/profile.d/99-proxy-limits.sh 2>/dev/null || true
  if command -v sysctl >/dev/null 2>&1; then
    run_privileged sysctl --system 2>/dev/null || true
  fi

  # 3. Restaurar SSH Drop-ins
  log_info "3/7 Restaurando configurações do OpenSSH..."
  run_privileged rm -f /etc/ssh/sshd_config.d/99-proxy.conf \
                       /etc/ssh/sshd_config.d/99-vtproxy.conf \
                       /etc/ssh/sshd_config.d/99-veltrix-proxy.conf 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    run_privileged systemctl restart ssh sshd 2>/dev/null || true
  fi

  # 4. Remover regras e scripts de iptables
  log_info "4/7 Removendo scripts do iptables..."
  run_privileged rm -f /usr/local/bin/vt-iptables
  if command -v iptables >/dev/null 2>&1; then
    run_privileged iptables -D INPUT -i tun+ -j ACCEPT 2>/dev/null || true
    run_privileged iptables -D FORWARD -i tun+ -j ACCEPT 2>/dev/null || true
    run_privileged iptables -D FORWARD -o tun+ -j ACCEPT 2>/dev/null || true
    run_privileged iptables -t raw -D PREROUTING -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
    run_privileged iptables -t raw -D OUTPUT -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    run_privileged ip6tables -t raw -D PREROUTING -p udp --dport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
    run_privileged ip6tables -t raw -D OUTPUT -p udp --sport 53 -m comment --comment "vtproxy-dnstt-notrack" -j CT --notrack 2>/dev/null || true
  fi

  # 5. Remover diretórios de configuração e logs
  log_info "5/7 Removendo dados, tokens, configurações e logs..."
  run_privileged rm -rf /etc/proxyvt \
                        /etc/vtproxy \
                        /etc/proxy \
                        /etc/udpgw \
                        /etc/btun \
                        /var/lib/vtproxy \
                        /var/log/proxy 2>/dev/null || true

  # 6. Remover arquivos de versão e cache
  log_info "6/7 Removendo arquivos de versão e cache..."
  run_privileged rm -f /etc/vt-menu-revision \
                       /etc/proxy-version \
                       /etc/udpgw-version \
                       /etc/proxyvt-version \
                       /tmp/.vt_update_check.json \
                       /root/.proxy_token \
                       "${HOME:-/root}/.proxy_token" 2>/dev/null || true

  # 7. Remover binários
  log_info "7/7 Removendo binários do sistema..."
  run_privileged rm -f /usr/local/bin/proxy-server \
                       /usr/local/bin/udpgw \
                       /usr/local/bin/vt.sh \
                       /usr/local/bin/vt 2>/dev/null || true

  echo
  log_success "VTProxy e todos os componentes foram desinstalados com sucesso!"
}

main() {
  parse_args "$@"

  if [[ "$MODE" == "uninstall" ]]; then
    ensure_sudo
    run_uninstall
    exit 0
  fi

  print_header

  # Step 0: Root & Sudo
  set_step_status 0 1
  ensure_sudo
  set_step_status 0 2 "Root OK"

  # Step 1: Dependências
  set_step_status 1 1
  ensure_dependencies
  set_step_status 1 2 "OK"

  # Step 2: Sincronização de Relógio
  set_step_status 2 1
  ensure_system_clock || true
  set_step_status 2 2 "NTP OK"

  # Step 3: Plataforma & Releases
  set_step_status 3 1
  detect_platform
  capture_active_services
  fetch_releases
  show_versions_and_select
  confirm_installation
  set_step_status 3 2 "Proxy ${VERSION}"

  # Parar serviços ativos se necessário (inclui BadVPN legado)
  if should_manage_services; then
    SERVICES_WERE_STOPPED=true
    stop_proxy_services
    stop_udpgw_server
  fi

  # Step 4: Binários (somente proxy — UDPGW é interno)
  set_step_status 4 1
  download_and_install_binary
  set_step_status 4 2 "${VERSION}"

  # Step 5: Kernel & Sysctl
  set_step_status 5 1
  configure_system_tuning
  set_step_status 5 2 "BBR OK"

  # Step 6: Script do Menu
  set_step_status 6 1
  install_menu_script
  install_provided_tokens
  local rev_installed="-"
  [[ -f "$MENU_REV_FILE" ]] && rev_installed=$(tr -d '\r\n' <"$MENU_REV_FILE")
  set_step_status 6 2 "vt rev ${rev_installed}"

  # Step 7: Serviços + migração automática BadVPN → udpgw.internal
  set_step_status 7 1
  refresh_existing_services
  disable_and_remove_legacy_udpgw
  if should_manage_services; then
    restart_proxy_services
  fi
  set_step_status 7 2 "vtproxy OK"

  INSTALL_COMPLETED=true
  print_finish_message
}

main "$@"
