#!/bin/sh
set -eu

CFG=/data/wgcf-account.toml
PROF=/data/wgcf-profile.conf
WPCONF=/data/wireproxy.conf
LICENSE_MARK=/data/.license-key
LOCK_DIR=/data/.register.lock

log() {
	echo "[wgcf-entrypoint] $*"
}

is_true() {
	case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
	true | 1 | yes | on) return 0 ;;
	*) return 1 ;;
	esac
}

# Strip CR/LF (INI injection) and escape a leading '$' (wireproxy expands
# values that start with '$' as environment variable references).
sanitize() {
	value="$(printf '%s' "$1" | tr -d '\r\n')"
	case "$value" in
	'$'*) value="\$$value" ;;
	esac
	printf '%s' "$value"
}

warn_if_open() {
	name="$1"
	addr="$2"
	user="$3"
	host="${addr%:*}"
	if [ -z "$user" ]; then
		case "$host" in
		127.0.0.1 | ::1 | localhost) : ;;
		*) log "WARNING: $name is exposed without authentication on $addr (set ${4:-}USER/${4:-}PASS or bind to 127.0.0.1)" ;;
		esac
	fi
}

acquire_lock() {
	i=0
	while ! mkdir "$LOCK_DIR" 2>/dev/null; do
		i=$((i + 1))
		if [ "$i" -ge 60 ]; then
			log "registration lock held for too long, proceeding anyway"
			return 0
		fi
		sleep 1
	done
}

release_lock() {
	rmdir "$LOCK_DIR" 2>/dev/null || true
}

# Wait until wireproxy listens on the given address. Best effort: if the
# kernel socket table is unavailable, skip verification instead of failing.
wait_for_proxy() {
	addr="$1"
	port="${addr##*:}"
	case "$port" in
	'' | *[!0-9]*)
		log "invalid port in $addr"
		return 1
		;;
	esac
	files=""
	[ -r /proc/net/tcp ] && files="$files /proc/net/tcp"
	[ -r /proc/net/tcp6 ] && files="$files /proc/net/tcp6"
	if [ -z "$files" ]; then
		log "cannot verify listener on $addr (/proc/net/tcp unavailable)"
		return 0
	fi
	hex=$(printf '%04X' "$port")
	i=0
	while [ "$i" -lt 15 ]; do
		if ! kill -0 "$pid" 2>/dev/null; then
			log "wireproxy exited before becoming ready"
			return 1
		fi
		# shellcheck disable=SC2086
		if awk -v suffix=":$hex" '$2 ~ suffix "$" { found = 1 } END { exit(found ? 0 : 1) }' $files 2>/dev/null; then
			log "listening on $addr"
			return 0
		fi
		i=$((i + 1))
		sleep 1
	done
	log "timed out waiting for $addr"
	return 1
}

# Root init: align the wgcf user with PUID/PGID and fix up /data ownership
# (named volumes or host bind mounts may be root-owned), then drop
# privileges before doing anything else.
if [ "$(id -u)" = "0" ]; then
	PUID="${PUID:-1000}"
	PGID="${PGID:-1000}"
	for v in "$PUID" "$PGID"; do
		case "$v" in
		'' | 0 | *[!0-9]*)
			log "invalid PUID/PGID '$v': must be a positive integer"
			exit 1
			;;
		esac
	done
	log "ensuring /data is owned by ${PUID}:${PGID}"
	[ "$(id -g wgcf)" != "$PGID" ] && groupmod -o -g "$PGID" wgcf
	[ "$(id -u wgcf)" != "$PUID" ] && usermod -o -u "$PUID" wgcf
	mkdir -p /data
	chown -R "$PUID:$PGID" /data || log "warning: could not fully chown /data"
	exec su-exec wgcf "$0" "$@"
fi

if [ ! -w /data ]; then
	log "no write access to /data (uid=$(id -u) gid=$(id -g)); start the container as root so PUID/PGID can chown /data, or make /data writable by the running user"
	exit 1
fi

mkdir -p /data

# 1) Register a new account on first boot, reuse it afterwards.
if [ ! -f "$CFG" ]; then
	log "no account found, registering a new Cloudflare Warp account..."
	acquire_lock
	trap release_lock EXIT
	# shellcheck disable=SC2086
	wgcf register --accept-tos --config "$CFG" ${DEVICE_MODEL:+--model "$DEVICE_MODEL"}
	release_lock
	trap - EXIT
	chmod 600 "$CFG" 2>/dev/null || true
else
	log "reusing existing account: $CFG"
fi

# 2) Bind an optional Warp+ license key (re-binds when the key changes).
if [ -n "${LICENSE_KEY:-}" ]; then
	current=""
	[ -f "$LICENSE_MARK" ] && current="$(cat "$LICENSE_MARK")"
	if [ "$current" != "$LICENSE_KEY" ]; then
		log "binding Warp+ license key..."
		wgcf update --license-key "$LICENSE_KEY" --config "$CFG"
		printf '%s' "$LICENSE_KEY" >"$LICENSE_MARK"
		chmod 600 "$LICENSE_MARK" 2>/dev/null || true
	fi
fi

# 3) Generate the WireGuard profile once.
if [ ! -f "$PROF" ]; then
	log "generating WireGuard profile..."
	# shellcheck disable=SC2086
	wgcf generate --config "$CFG" -p "$PROF" ${KEEPALIVE:+--keepalive "$KEEPALIVE"}
	chmod 600 "$PROF" 2>/dev/null || true
fi

# 4) Emit the wireproxy config (import the wgcf profile, add proxy sections).
socks_addr="${SOCKS_ADDR:-0.0.0.0:25344}"
http_addr="${HTTP_ADDR:-0.0.0.0:25345}"
socks_on=false
http_on=false
is_true "${ENABLE_SOCKS:-true}" && socks_on=true
is_true "${ENABLE_HTTP:-true}" && http_on=true

{
	echo "WGConfig = $PROF"

	if [ "$socks_on" = true ]; then
		echo "[Socks5]"
		echo "BindAddress = $socks_addr"
		if [ -n "${SOCKS_USER:-}" ]; then
			echo "Username = $(sanitize "$SOCKS_USER")"
			echo "Password = $(sanitize "${SOCKS_PASS:-}")"
		fi
	fi

	if [ "$http_on" = true ]; then
		echo "[http]"
		echo "BindAddress = $http_addr"
		if [ -n "${HTTP_USER:-}" ]; then
			echo "Username = $(sanitize "$HTTP_USER")"
			echo "Password = $(sanitize "${HTTP_PASS:-}")"
		fi
	fi
} >"$WPCONF"
chmod 600 "$WPCONF" 2>/dev/null || true

if [ "$socks_on" = false ] && [ "$http_on" = false ]; then
	log "WARNING: both ENABLE_SOCKS and ENABLE_HTTP are disabled; nothing will be exposed"
fi
if [ "$socks_on" = true ]; then
	warn_if_open "SOCKS5" "$socks_addr" "${SOCKS_USER:-}" "SOCKS_"
fi
if [ "$http_on" = true ]; then
	warn_if_open "HTTP" "$http_addr" "${HTTP_USER:-}" "HTTP_"
fi

# 5) Validate, then run. Translate SIGTERM into SIGINT for a graceful shutdown.
log "validating wireproxy configuration..."
wireproxy -n -c "$WPCONF"

log "starting wireproxy..."
wireproxy -c "$WPCONF" &
pid=$!
trap 'kill -INT "$pid" 2>/dev/null || true' TERM INT

if [ "$socks_on" = true ] && ! wait_for_proxy "$socks_addr"; then
	kill -INT "$pid" 2>/dev/null || true
	exit 1
fi
if [ "$http_on" = true ] && ! wait_for_proxy "$http_addr"; then
	kill -INT "$pid" 2>/dev/null || true
	exit 1
fi

wait "$pid"