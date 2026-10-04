#!/usr/bin/env bash
#
# TBlog install bundle -- Ubuntu 26.04 edition.
#
# Takes an administrator from a bare server to a running, HTTPS-enabled
# TBlog install in /opt/tblog, in six stages that can be run together
# (walk-through, no arguments) or one at a time with a switch:
#
#   --01-install        unpack TBlog into /opt/tblog, create the 'tblog'
#                       system user, Python venv and instance config
#   --02-apacheconfig   Apache2 + mod_wsgi virtual host for your domain
#   --03-letsencrypt    Let's Encrypt certificate and HTTPS redirect
#   --04-customdomain   give a blog its own domain name
#   --05-adduser        create users (and their blogs), enrol 2FA
#   --06-themes         install more themes from a theme tarball
#                       (tblog_themes_v<version>.tar.gz, or any theme .zip)
#   --status            show which stages look complete
#
# Short forms work too: -1 ... -5, or e.g. -01-install. Run with -h for the
# full usage text. README.md next to this script explains everything.
#
# --- Layout of this file (so other platforms are easy to produce) ---
#   1. BUNDLE IDENTITY      version + checksum, stamped by the build script
#   2. PLATFORM LAYER       everything that differs between operating
#                           systems: package manager, package names, Apache
#                           file locations and commands, firewall, certbot.
#                           A new platform is a copy of this file with only
#                           this section rewritten.
#   3. COMMON HELPERS       prompts, validation, config-file editing
#   4. STAGES               the six stages, written purely in terms of the
#                           platform-layer functions
#   5. MAIN                 argument parsing, self-elevation, dispatch
#
# Every stage checks what it needs and aborts with an explanation if an
# earlier stage has not been done; none assumes anything about the past.

set -euo pipefail

# =========================================================================
# 1. BUNDLE IDENTITY (stamped by scripts/tblog-build-install-bundle.sh)
# =========================================================================
BUNDLE_VERSION="1.5.0"
BUNDLE_SHA256="656523e52f37d1c4239b79cadd91aeb8a7a8934a544093ef521803bfa1a58051"
THEMES_SHA256="02d4ce37575b64138d9feacba0f9b37a45096ae627a47291953dd2bb9d8b48fd"
BUNDLE_PLATFORM="ubuntu-26.4"

# =========================================================================
# 2. PLATFORM LAYER -- Ubuntu 26.04 (Apache2 + mod_wsgi, apt, ufw, certbot)
# =========================================================================
PLATFORM_NAME="Ubuntu 26.04"
PLATFORM_PKGS_CORE=(apache2 libapache2-mod-wsgi-py3 python3 python3-venv python3-pip python3-pil rsync curl)
PLATFORM_PKGS_TLS=(certbot python3-certbot-apache)

platform_check() {
    # Warn (and let the user decide) if this is not the OS this bundle was written for.
    local id="" ver=""
    if [[ -r /etc/os-release ]]; then
        id="$(. /etc/os-release; echo "${ID:-}")"
        ver="$(. /etc/os-release; echo "${VERSION_ID:-}")"
    fi
    if [[ "$id" != "ubuntu" || "$ver" != "26.04" ]]; then
        warn "This bundle is written for $PLATFORM_NAME, but this looks like '${id:-unknown} ${ver:-unknown}'."
        ask_yn "Carry on anyway?" n || die "Cancelled."
    fi
}

platform_pkg_install() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y "$@"
}

platform_apache_installed()  { command -v apache2ctl >/dev/null 2>&1; }
platform_apache_wsgi_conf()  { echo /etc/apache2/conf-available/tblog-wsgi.conf; }
platform_apache_site_conf()  { echo /etc/apache2/sites-available/tblog.conf; }
platform_apache_ssl_conf()   { echo /etc/apache2/sites-available/tblog-le-ssl.conf; }

platform_apache_vhost_files() {
    # Every file that holds a TBlog virtual host (the plain one, plus the HTTPS one if it exists).
    local f
    for f in "$(platform_apache_site_conf)" "$(platform_apache_ssl_conf)"; do
        [[ -f "$f" ]] && echo "$f"
    done
    return 0
}

platform_apache_install_conf() {
    # Copy the ready-made Apache files from the unpacked TBlog into place.
    install -m 644 "$TBLOG_HOME/deploy/apache/tblog-wsgi.conf" "$(platform_apache_wsgi_conf)"
    install -m 644 "$TBLOG_HOME/deploy/apache/tblog.conf" "$(platform_apache_site_conf)"
}

platform_apache_enable() {
    a2enmod wsgi
    a2enconf tblog-wsgi
    a2ensite tblog.conf
}

platform_apache_disable_default() { a2dissite 000-default.conf || true; }
platform_apache_configtest()      { apache2ctl configtest; }
platform_apache_reload()          { systemctl reload apache2; }

platform_firewall_open() {
    if command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active'; then
        log "ufw is active: allowing 'Apache Full' (ports 80 and 443)."
        ufw allow 'Apache Full'
    else
        log "No active ufw firewall found; leaving the firewall alone."
    fi
}

platform_add_system_user() {
    useradd --system --home-dir "$TBLOG_HOME" --shell /usr/sbin/nologin "$TBLOG_USER"
}

platform_certbot_install() { platform_pkg_install "${PLATFORM_PKGS_TLS[@]}"; }

platform_certbot_run() {
    # platform_certbot_run <email> <staging:0|1> <domain>...
    local email="$1" staging="$2"; shift 2
    local args=(--apache --non-interactive --agree-tos --redirect --expand
                --cert-name tblog -m "$email")
    [[ "$staging" == "1" ]] && args+=(--staging)
    local d
    for d in "$@"; do args+=(-d "$d"); done
    certbot "${args[@]}"
}

platform_certbot_renewal_hint() {
    systemctl list-timers 2>/dev/null | grep -i certbot || true
}

# =========================================================================
# 3. COMMON HELPERS
# =========================================================================
TBLOG_HOME="/opt/tblog"
TBLOG_USER="tblog"
TBLOG_GROUP="tblog"
TBLOG_CFG="$TBLOG_HOME/instance/tblog.cfg"

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "$SELF")"
# The tarballs are shared by every platform and live in ../common (install/common);
# a copy placed next to this script is used instead if present.
COMMON_DIR="$SELF_DIR/../common"
[[ -d "$COMMON_DIR" ]] || COMMON_DIR="$SELF_DIR"

if [[ -t 1 ]]; then
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_BLD=$'\033[1m'; C_OFF=$'\033[0m'
else
    C_RED=""; C_GRN=""; C_YEL=""; C_BLD=""; C_OFF=""
fi

log()    { echo "${C_GRN}==>${C_OFF} $*"; }
warn()   { echo "${C_YEL}WARNING:${C_OFF} $*" >&2; }
die()    { echo "${C_RED}ERROR:${C_OFF} $*" >&2; exit 1; }
header() { echo; echo "${C_BLD}=== $* ===${C_OFF}"; }

ask() {
    # ask <var> <prompt> [default]
    local __var="$1" prompt="$2" def="${3:-}" reply
    if [[ -n "$def" ]]; then read -r -p "$prompt [$def]: " reply; reply="${reply:-$def}"
    else read -r -p "$prompt: " reply; fi
    printf -v "$__var" '%s' "$reply"
}

ask_yn() {
    # ask_yn <prompt> <y|n default>; returns 0 for yes
    local prompt="$1" def="${2:-y}" reply hint="[Y/n]"
    [[ "$def" == "n" ]] && hint="[y/N]"
    while true; do
        read -r -p "$prompt $hint " reply
        reply="${reply:-$def}"
        case "${reply,,}" in y|yes) return 0 ;; n|no) return 1 ;; esac
        echo "Please answer y or n."
    done
}

valid_hostname() {
    [[ "$1" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] && [[ ${#1} -le 253 ]]
}

ask_hostname() {
    # ask_hostname <var> <prompt> [default]
    local __var="$1" prompt="$2" def="${3:-}" value
    while true; do
        ask value "$prompt" "$def"
        value="${value,,}"
        if valid_hostname "$value"; then printf -v "$__var" '%s' "$value"; return 0; fi
        echo "'$value' is not a valid domain name (e.g. blog.example.com; no http://, path or spaces)."
    done
}

as_tblog() {
    # Run a command as the unprivileged tblog user (we are root by now).
    runuser -u "$TBLOG_USER" -- env HOME="$TBLOG_HOME" "$@"
}

tblog_admin() { as_tblog "$TBLOG_HOME/venv/bin/python3" "$TBLOG_HOME/bin/tblog-admin" "$@"; }

install_complete() {
    [[ -f "$TBLOG_HOME/wsgi.py" && -x "$TBLOG_HOME/venv/bin/python3" && -f "$TBLOG_CFG" ]] \
        && id "$TBLOG_USER" >/dev/null 2>&1
}

require_install() {
    install_complete || die "TBlog is not installed in $TBLOG_HOME yet (or the install is incomplete). Run stage 1 first:  $0 --01-install"
}

require_apache_conf() {
    require_install
    platform_apache_installed || die "Apache2 is not installed. Run stage 1 first:  $0 --01-install"
    [[ -f "$(platform_apache_site_conf)" ]] \
        || die "No TBlog Apache site found at $(platform_apache_site_conf). Run stage 2 first:  $0 --02-apacheconfig"
}

ssl_present() { [[ -f "$(platform_apache_ssl_conf)" ]]; }

current_main_host() {
    awk '/^[[:space:]]*ServerName[[:space:]]/ {print $2; exit}' "$(platform_apache_site_conf)" 2>/dev/null || true
}

current_aliases() {
    # Aliases inside the "tblog-aliases" marker block of the plain vhost.
    awk '/BEGIN tblog-aliases/ {f=1; next} /END tblog-aliases/ {f=0} f && /ServerAlias/ {sub(/.*ServerAlias[ \t]+/, ""); print}' \
        "$(platform_apache_site_conf)" 2>/dev/null | tr -s ' ' '\n' | sed '/^$/d' || true
}

set_aliases() {
    # set_aliases "<alias> <alias> ..."  -- rewrites the marker block in every TBlog vhost file.
    local aliases="$1" file tmp
    while IFS= read -r file; do
        tmp="$(mktemp)"
        awk -v aliases="$aliases" '
            /BEGIN tblog-aliases/ { skip=1; next }
            /END tblog-aliases/   { skip=0; next }
            skip { next }
            { print }
            /^[ \t]*ServerName[ \t]/ && !done {
                print "    # BEGIN tblog-aliases"
                if (aliases != "") print "    ServerAlias " aliases
                print "    UseCanonicalName Off"
                print "    # END tblog-aliases"
                done = 1
            }' "$file" > "$tmp"
        cat "$tmp" > "$file"
        rm -f "$tmp"
    done < <(platform_apache_vhost_files)
}

cfg_set() {
    # cfg_set KEY 'python literal'  -- set one line in instance/tblog.cfg, replacing any earlier one.
    local key="$1" val="$2" tmp
    [[ -f "$TBLOG_CFG" ]] || die "$TBLOG_CFG does not exist. Run stage 1 first."
    tmp="$(mktemp)"
    grep -v -E "^${key}[[:space:]]*=" "$TBLOG_CFG" > "$tmp" || true
    printf '%s = %s\n' "$key" "$val" >> "$tmp"
    cat "$tmp" > "$TBLOG_CFG"
    rm -f "$tmp"
    chown "$TBLOG_USER:$TBLOG_GROUP" "$TBLOG_CFG"
    chmod 600 "$TBLOG_CFG"
}

apache_reload_checked() {
    log "Checking the Apache configuration ..."
    platform_apache_configtest || die "Apache reports a configuration error (above). Nothing has been reloaded; fix it and re-run this stage."
    log "Reloading Apache ..."
    platform_apache_reload
}

dns_check() {
    # dns_check <host>  -- warn if the name doesn't resolve.
    if getent ahosts "$1" >/dev/null 2>&1; then
        log "DNS: $1 resolves to $(getent ahosts "$1" | awk '{print $1}' | sort -u | paste -sd' ' -)"
        return 0
    fi
    warn "DNS: $1 does not resolve yet. Let's Encrypt (and your visitors) need a public DNS record pointing at this server."
    return 1
}

# =========================================================================
# 4. STAGES
# =========================================================================

# ---- Stage 1: install -----------------------------------------------------
stage_01_install() {
    header "Stage 1 of 6: install TBlog into $TBLOG_HOME"
    platform_check

    local tarball="$SELF_DIR/tblog_v${BUNDLE_VERSION}.tar.gz"
    [[ -f "$tarball" ]] || tarball="$COMMON_DIR/tblog_v${BUNDLE_VERSION}.tar.gz"
    [[ -f "$tarball" ]] || die "Cannot find $tarball. Keep the install folder intact (this script plus ../common)."
    if [[ ! "$BUNDLE_SHA256" =~ ^0+$ ]]; then
        log "Verifying the tarball checksum ..."
        echo "$BUNDLE_SHA256  $tarball" | sha256sum -c --quiet - \
            || die "Checksum mismatch: the tarball is damaged or is not the one this script was built for."
    fi

    local upgrading=0
    if [[ -f "$TBLOG_HOME/VERSION" ]]; then
        upgrading=1
        log "An existing install was found: TBlog $(cat "$TBLOG_HOME/VERSION"). Bundle $BUNDLE_VERSION will replace the program files."
        echo "Your data (instance/), installed themes (themes_store/) and Python venv are kept."
        ask_yn "Upgrade the existing install?" y || die "Cancelled."
    else
        echo "This will install packages, create the '$TBLOG_USER' system user and unpack TBlog into $TBLOG_HOME."
        ask_yn "Continue?" y || die "Cancelled."
    fi

    log "Installing system packages (${PLATFORM_PKGS_CORE[*]}) ..."
    platform_pkg_install "${PLATFORM_PKGS_CORE[@]}"

    if id "$TBLOG_USER" >/dev/null 2>&1; then
        log "System user '$TBLOG_USER' already exists."
    else
        log "Creating system user '$TBLOG_USER' ..."
        platform_add_system_user
    fi

    log "Unpacking TBlog ..."
    local tmp; tmp="$(mktemp -d)"
    tar -xzf "$tarball" -C "$tmp"
    [[ -f "$tmp/tblog/wsgi.py" ]] || die "The tarball does not look like a TBlog bundle (no tblog/wsgi.py)."
    mkdir -p "$TBLOG_HOME"
    rsync -a --delete \
        --exclude=/instance --exclude=/themes_store --exclude=/venv --exclude=/backups \
        --exclude=/debug --exclude=/.git-credentials --exclude=/.gitconfig \
        "$tmp/tblog/" "$TBLOG_HOME/"
    rm -rf "$tmp"
    echo "$BUNDLE_VERSION" > "$TBLOG_HOME/BUNDLE_VERSION"
    mkdir -p "$TBLOG_HOME/instance" "$TBLOG_HOME/backups"
    chown -R "$TBLOG_USER:$TBLOG_GROUP" "$TBLOG_HOME"
    chmod 700 "$TBLOG_HOME/instance" "$TBLOG_HOME/backups"

    if [[ ! -x "$TBLOG_HOME/venv/bin/python3" ]]; then
        log "Creating the Python virtual environment ..."
        as_tblog python3 -m venv --system-site-packages "$TBLOG_HOME/venv"
    fi
    log "Installing Python dependencies ..."
    as_tblog "$TBLOG_HOME/venv/bin/pip" install --upgrade pip
    as_tblog "$TBLOG_HOME/venv/bin/pip" install -r "$TBLOG_HOME/requirements.txt"

    if [[ -f "$TBLOG_CFG" ]]; then
        log "Keeping the existing $TBLOG_CFG (changing SECRET_KEY would log everyone out)."
    else
        log "Generating $TBLOG_CFG with a new SECRET_KEY ..."
        local key; key="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
        printf '# TBlog instance configuration -- server-specific.\nSECRET_KEY = "%s"\n' "$key" > "$TBLOG_CFG"
        chown "$TBLOG_USER:$TBLOG_GROUP" "$TBLOG_CFG"
        chmod 600 "$TBLOG_CFG"
    fi

    log "Creating the database and installing the bundled themes ..."
    tblog_admin db-init
    tblog_admin sync-library-themes

    if [[ -f "$(platform_apache_site_conf)" ]]; then
        touch "$TBLOG_HOME/wsgi.py"
        apache_reload_checked
    fi

    log "TBlog ${BUNDLE_VERSION} is installed in $TBLOG_HOME."
    if (( upgrading )); then echo "Upgrade complete."; else echo "Next: stage 2 (--02-apacheconfig)."; fi
}

# ---- Stage 2: Apache ------------------------------------------------------
stage_02_apacheconfig() {
    header "Stage 2 of 6: Apache2 virtual host"
    require_install

    local site; site="$(platform_apache_site_conf)"
    local host; host="$(current_main_host)"
    [[ "$host" == "blog.example.com" ]] && host=""

    echo "TBlog needs a domain name that already points (or will point) at this server."
    echo "This is the 'main address': admin and login pages live here."
    ask_hostname host "Main domain name for TBlog" "$host"

    if [[ -f "$site" ]]; then
        warn "$site already exists."
        ask_yn "Replace it (a backup is kept)? Answer n to only update its ServerName." n && {
            cp -a "$site" "$site.bak-$(date +%Y%m%d%H%M%S)"
            platform_apache_install_conf
        }
    else
        platform_apache_install_conf
    fi

    local f
    while IFS= read -r f; do
        sed -i -E "s|^([[:space:]]*ServerName[[:space:]]+).*|\1${host}|" "$f"
    done < <(platform_apache_vhost_files)

    log "Telling TBlog its main address ..."
    cfg_set TBLOG_MAIN_HOSTS "[\"$host\"]"

    log "Enabling mod_wsgi, the TBlog daemon config and the site ..."
    platform_apache_enable
    if ask_yn "Disable Apache's default 'It works' site so only TBlog answers?" y; then
        platform_apache_disable_default
    fi
    platform_firewall_open
    apache_reload_checked

    dns_check "$host" || true
    log "Testing locally ..."
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $host" http://127.0.0.1/ || true)"
    if [[ "$code" =~ ^(200|301|302)$ ]]; then
        log "TBlog answered with HTTP $code for $host."
    else
        warn "Got HTTP '${code:-no response}' from TBlog. Look at the Apache error log (/var/log/apache2/tblog_error.log)."
    fi
    echo "Next: stage 3 (--03-letsencrypt) once DNS for $host points at this server."
}

# ---- Stage 3: Let's Encrypt -----------------------------------------------
stage_03_letsencrypt() {
    header "Stage 3 of 6: Let's Encrypt certificate (HTTPS)"
    require_apache_conf

    local host; host="$(current_main_host)"
    [[ -n "$host" && "$host" != "blog.example.com" ]] \
        || die "The Apache site has no real ServerName yet. Run stage 2 first:  $0 --02-apacheconfig"

    local domains=("$host") a
    while IFS= read -r a; do [[ -n "$a" && "$a" != *'*'* ]] && domains+=("$a"); done < <(current_aliases)

    echo "A certificate will be requested for: ${domains[*]}"
    echo "Requirements: each name must already resolve to this server, and port 80 must be reachable from the internet."
    local d ok=1
    for d in "${domains[@]}"; do dns_check "$d" || ok=0; done
    (( ok )) || ask_yn "Some names do not resolve. Try anyway?" n || die "Cancelled. Fix DNS, then re-run stage 3."

    local email
    ask email "Email address for expiry warnings from Let's Encrypt"
    [[ "$email" == *@*.* ]] || die "That does not look like an email address."
    echo "Let's Encrypt's terms: https://letsencrypt.org/repository/"
    ask_yn "Do you agree to the Let's Encrypt Subscriber Agreement?" n || die "The agreement is required to get a certificate."
    local staging=0
    ask_yn "Use the Let's Encrypt TEST service first (certificate will not be trusted by browsers)?" n && staging=1

    log "Installing certbot ..."
    platform_certbot_install
    log "Requesting the certificate ..."
    platform_certbot_run "$email" "$staging" "${domains[@]}" \
        || die "certbot failed (see above). Common causes: DNS not pointing here yet, port 80 blocked, rate limits."

    cfg_set SESSION_COOKIE_SECURE "True"
    cfg_set TBLOG_MAPPED_SCHEME '"https"'
    apache_reload_checked
    log "Automatic renewal:"
    platform_certbot_renewal_hint
    log "Check: curl -I https://$host/"
    (( staging )) && warn "You used the TEST service. Re-run stage 3 and answer n to get a real certificate."
    echo "Next: stage 4 (--04-customdomain) for blog-specific domains, and stage 5 (--05-adduser)."
}

# ---- Stage 4: custom domains ------------------------------------------------
stage_04_customdomain() {
    header "Stage 4 of 6: custom domain for a blog"
    require_apache_conf

    local main; main="$(current_main_host)"
    ssl_present || warn "No HTTPS site yet (stage 3). Domains will work over plain HTTP only until you run stage 3 again afterwards."

    echo "Existing accounts / blogs:"
    tblog_admin list-users || true
    echo "Blogs that already have domains:"
    tblog_admin list-domains || true
    echo
    local slug
    ask slug "Blog slug to give a domain to (usually the username)"
    [[ -n "$slug" ]] || die "No blog given."

    local hosts=() h
    echo "Enter up to 3 domain names for this blog, space separated. The first is the primary one."
    ask_hostname h "First domain name"
    hosts+=("$h")
    while (( ${#hosts[@]} < 3 )); do
        read -r -p "Another domain (blank to finish): " h
        [[ -z "$h" ]] && break
        h="${h,,}"
        if valid_hostname "$h"; then hosts+=("$h"); else echo "Not a valid domain name."; fi
    done

    echo
    echo "DNS: at your DNS provider, create for each name an A/AAAA record pointing at this server's IP,"
    echo "or a CNAME pointing at $main. Wildcards cannot get certificates this way, so list names explicitly."
    for h in "${hosts[@]}"; do dns_check "$h" || true; done
    ask_yn "Continue?" y || die "Cancelled."

    log "Registering the domains with the blog ..."
    if ! tblog_admin set-domains "$slug" "${hosts[@]}"; then
        ask_yn "Take a domain another blog already holds (--take)?" n || die "Cancelled."
        tblog_admin set-domains --take "$slug" "${hosts[@]}"
    fi

    local all=() seen=" " a
    for a in $(current_aliases) "${hosts[@]}"; do
        [[ "$seen" == *" $a "* ]] && continue
        seen+="$a "; all+=("$a")
    done
    log "Adding the names to Apache (${all[*]}) ..."
    set_aliases "${all[*]}"
    if ssl_present; then cfg_set TBLOG_MAPPED_SCHEME '"https"'; else cfg_set TBLOG_MAPPED_SCHEME '"http"'; fi
    apache_reload_checked

    if ssl_present; then
        if ask_yn "Extend the Let's Encrypt certificate to cover the new names now?" y; then
            local email
            ask email "Email address for Let's Encrypt"
            platform_certbot_run "$email" 0 "$main" "${all[@]}" \
                || warn "certbot failed. Fix the cause (usually DNS), then run stage 4 again with the same names."
            apache_reload_checked
        fi
    fi
    log "Done. Blog '$slug' should answer at: ${hosts[*]}"
    echo "Owners log in at https://$main/ ; see DOMAIN-MAPPING.md in $TBLOG_HOME for how the edit button behaves on mapped domains."
}

# ---- Stage 5: users -----------------------------------------------------------
stage_05_adduser() {
    header "Stage 5 of 6: add users"
    require_install

    echo "Each user gets one blog, a published Welcome post and mandatory 2FA."
    echo "Tip: make the first account an administrator (admins manage the shared theme library)."
    while true; do
        local user title args=()
        while true; do
            ask user "Username"
            [[ "$user" =~ ^[A-Za-z0-9._-]{2,64}$ ]] && break
            echo "Use 2-64 letters, digits, '.', '_' or '-'."
        done
        ask title "Blog title (blank for the default)"
        args=(create-user "$user")
        ask_yn "Make '$user' an administrator?" n && args+=(--admin)
        [[ -n "$title" ]] && args+=(--blog-title "$title")

        echo "You will now be asked to choose a password (at least 8 characters); then a 2FA QR code is shown."
        tblog_admin "${args[@]}" || { warn "Creating '$user' failed (see above)."; ask_yn "Try another user?" n && continue || break; }

        local png="$TBLOG_HOME/instance/${user}-2fa-qr.png"
        echo
        echo "Scan the QR code above with an authenticator app (Google Authenticator, Authy, 1Password ...)."
        read -r -p "Press Enter once it is scanned and the code works to delete the saved QR image ... " _
        rm -f "$png" && log "Deleted $png (it contained the 2FA secret)."

        local host; host="$(current_main_host)"
        [[ -n "$host" ]] && echo "Log in at: $(ssl_present && echo https || echo http)://$host/auth/login"
        ask_yn "Add another user?" n || break
    done
}

# ---- Stage 6: themes ----------------------------------------------------------
stage_06_themes() {
    header "Stage 6 of 6: install themes"
    require_install

    local file="${THEMES_SRC:-$COMMON_DIR/tblog_themes_v${BUNDLE_VERSION}.tar.gz}"
    [[ -z "${THEMES_SRC:-}" && ! -f "$file" ]] && file="$SELF_DIR/tblog_themes_v${BUNDLE_VERSION}.tar.gz"
    if [[ ! -f "$file" ]]; then
        warn "No theme tarball found at $file."
        ask file "Path to a theme tarball (.tar.gz) or a single theme .zip"
        [[ -f "$file" ]] || die "No such file: $file"
    fi

    local tmp; tmp="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" RETURN

    case "$file" in
        *.zip)
            cp "$file" "$tmp/" ;;
        *.tar.gz|*.tgz)
            if [[ "$(basename "$file")" == "tblog_themes_v${BUNDLE_VERSION}.tar.gz" && ! "$THEMES_SHA256" =~ ^0+$ ]]; then
                log "Verifying the tarball checksum ..."
                echo "$THEMES_SHA256  $file" | sha256sum -c --quiet - \
                    || die "Checksum mismatch: the themes tarball is damaged or is not the one this script was built for."
            fi
            if tar -tzf "$file" | grep -qE '(^|/)\.\.(/|$)|^/'; then
                die "The tarball contains unsafe paths; refusing to unpack it."
            fi
            tar -xzf "$file" -C "$tmp" ;;
        *) die "Expected a .tar.gz or .zip file, not: $file" ;;
    esac

    local zips=() z
    while IFS= read -r z; do zips+=("$z"); done < <(find "$tmp" -type f -name '*.zip' | sort)
    (( ${#zips[@]} )) || die "No theme bundles (.zip files) found in $file."

    if [[ -n "$(find "$tmp" -type f -name 'LICENSE.md' | head -n1)" ]]; then
        echo "These themes come with the same licence as TBlog (see LICENSE.md in the install folder)."
    fi

    echo "Found ${#zips[@]} theme bundle(s):"
    for z in "${zips[@]}"; do echo "  - $(basename "$z")"; done
    local chosen=()
    if ask_yn "Install all of them into the shared theme library?" y; then
        chosen=("${zips[@]}")
    else
        for z in "${zips[@]}"; do ask_yn "Install $(basename "$z")?" y && chosen+=("$z"); done
    fi
    (( ${#chosen[@]} )) || { log "Nothing selected."; return 0; }

    chmod -R a+rX "$tmp"   # the tblog user installs them, so it must be able to read the files
    local ok=0 bad=0
    for z in "${chosen[@]}"; do
        if tblog_admin install-theme "$z"; then ok=$((ok + 1)); else bad=$((bad + 1)); warn "Could not install $(basename "$z")."; fi
    done
    log "Installed $ok theme(s), $bad failed."
    echo "Each user can now add them to their blog from the Themes page (Library). Installing again upgrades in place."
    return 0
}

stage_status() {
    header "Status"
    local ver="not installed" host aliases n
    [[ -f "$TBLOG_HOME/VERSION" ]] && ver="TBlog $(cat "$TBLOG_HOME/VERSION")"
    echo "Bundle:  $BUNDLE_VERSION ($BUNDLE_PLATFORM)"
    echo "Install: $ver"
    if install_complete; then echo "  1 install        ${C_GRN}done${C_OFF}"; else echo "  1 install        ${C_YEL}not done${C_OFF}"; fi
    host="$(current_main_host)"
    if [[ -n "$host" && "$host" != "blog.example.com" ]] && platform_apache_installed; then
        echo "  2 apacheconfig   ${C_GRN}done${C_OFF} (main address $host)"
    else echo "  2 apacheconfig   ${C_YEL}not done${C_OFF}"; fi
    if ssl_present; then echo "  3 letsencrypt    ${C_GRN}done${C_OFF}"; else echo "  3 letsencrypt    ${C_YEL}not done${C_OFF}"; fi
    aliases="$(current_aliases | paste -sd' ' -)"
    if [[ -n "$aliases" ]]; then echo "  4 customdomain   ${C_GRN}done${C_OFF} ($aliases)"; else echo "  4 customdomain   ${C_YEL}none set${C_OFF} (optional)"; fi
    if install_complete; then
        n="$(tblog_admin list-users 2>/dev/null | grep -c . || true)"
        echo "  5 adduser        users listed: $n"
    else echo "  5 adduser        ${C_YEL}not done${C_OFF}"; fi
    if install_complete; then
        n="$(tblog_admin list-themes 2>/dev/null | grep -c . || true)"
        echo "  6 themes         library entries listed: $n"
    else echo "  6 themes         ${C_YEL}not done${C_OFF}"; fi
}

# =========================================================================
# 5. MAIN
# =========================================================================
usage() {
    cat <<USAGE
TBlog install bundle $BUNDLE_VERSION ($PLATFORM_NAME)

Usage: $(basename "$0") [stage ...]

With no arguments, walks you through every stage, asking before each.
With one or more stage switches, runs just those stages, in the order given.

  -1, --01-install        install TBlog into $TBLOG_HOME
  -2, --02-apacheconfig   configure the Apache2 virtual host
  -3, --03-letsencrypt    get an HTTPS certificate
  -4, --04-customdomain   map a domain name to a blog
  -5, --05-adduser        create users
  -6, --06-themes [FILE]  install themes from the themes tarball next to this
                          script, or from FILE (a theme tarball or a theme .zip)
      --all               same as no arguments
      --status            show what looks done
  -h, --help              this text
  -V, --version           print the bundle version

The script asks for administrator rights itself (via sudo, which asks for
your own password) when it needs them.
USAGE
}

normalise_stage() {
    local a="${1#-}"; a="${a#-}"; a="${a,,}"
    case "$a" in
        1|01|01-install|install)                 echo 1 ;;
        2|02|02-apacheconfig|apacheconfig|apache) echo 2 ;;
        3|03|03-letsencrypt|letsencrypt)         echo 3 ;;
        4|04|04-customdomain|customdomain|domain) echo 4 ;;
        5|05|05-adduser|adduser|user|users)      echo 5 ;;
        6|06|06-themes|themes|theme)             echo 6 ;;
        *) echo "" ;;
    esac
}

elevate() {
    [[ $EUID -eq 0 ]] && return 0
    echo "TBlog's installer needs administrator rights."
    if command -v sudo >/dev/null 2>&1; then
        echo "Re-running with sudo (enter YOUR password if asked) ..."
        exec sudo -- bash "$SELF" "$@"
    fi
    echo "sudo is not available. Re-running with su (enter the ROOT password) ..."
    # shellcheck disable=SC2046
    exec su root -c "$(printf '%q ' bash "$SELF" "$@")"
}

run_stage() {
    case "$1" in
        1) stage_01_install ;;      2) stage_02_apacheconfig ;;
        3) stage_03_letsencrypt ;;  4) stage_04_customdomain ;;
        5) stage_05_adduser ;;      6) stage_06_themes ;;
    esac
}

main() {
    local stages=() want_all=0 want_status=0 arg s
    THEMES_SRC=""
    for arg in "$@"; do
        if [[ "$arg" != -* && -f "$arg" ]]; then THEMES_SRC="$(readlink -f "$arg")"; continue; fi
        case "${arg#-}" in
            h|-help)    usage; exit 0 ;;
            V|-version) echo "$BUNDLE_VERSION"; exit 0 ;;
            -all|all)   want_all=1; continue ;;
            -status|status) want_status=1; continue ;;
        esac
        s="$(normalise_stage "$arg")"
        [[ -n "$s" ]] || { usage >&2; die "Unknown option: $arg"; }
        stages+=("$s")
    done

    [[ -t 0 ]] || die "This installer asks questions, so it must be run from a terminal."
    elevate "$@"

    if (( want_status )); then stage_status; exit 0; fi

    if (( ${#stages[@]} )); then
        for s in "${stages[@]}"; do run_stage "$s"; done
        exit 0
    fi

    # Walk-through of every stage.
    echo "${C_BLD}TBlog install bundle $BUNDLE_VERSION ($PLATFORM_NAME)${C_OFF}"
    stage_status
    for s in 1 2 3 4 5 6; do
        echo
        ask_yn "Run stage $s now?" y || continue
        run_stage "$s"
    done
    echo
    stage_status
    log "Finished. Re-run any stage later with its switch (see -h)."
}

main "$@"
