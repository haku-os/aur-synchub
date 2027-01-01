#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SYNCHUB_BIN="$ROOT_DIR/synchub"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aur-synchub-test.XXXXXX")"

cleanup() {
    sudo rm -rf "$TMP_ROOT" 2>/dev/null || rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

PASS=0
FAIL=0

pass() {
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$1"
}

fail() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1" >&2
}

assert_eq() {
    local desc="$1" actual="$2" expected="$3"
    if [[ "$actual" == "$expected" ]]; then
        pass "$desc"
    else
        fail "$desc (esperado='$expected', actual='$actual')"
    fi
}

assert_contains() {
    local desc="$1" haystack="$2" needle="$3"
    if grep -Fq -- "$needle" <<< "$haystack"; then
        pass "$desc"
    else
        fail "$desc (falta='$needle')"
    fi
}

# Entorno aislado (sin tocar /z-drive, /home/*, /etc/skel ni systemd real)
STUB_BIN="$TMP_ROOT/stub-bin"
DRIVE_ROOT="$TMP_ROOT/z-drive"
STATE_DIR="$DRIVE_ROOT/.sync-state"
CONF_DIR="$TMP_ROOT/etc/synchub/targets.d"
HOMES_DIR="$TMP_ROOT/home"
SKEL_DIR="$TMP_ROOT/etc/skel"

mkdir -p "$STUB_BIN" "$DRIVE_ROOT" "$CONF_DIR" "$HOMES_DIR/alice" "$HOMES_DIR/bob" "$SKEL_DIR"

# Stub de systemctl para no habilitar timers reales en la máquina de pruebas
cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$STUB_BIN/systemctl"

run_synchub() {
    PATH="$STUB_BIN:$PATH" \
    SYNCHUB_CONF_DIR="$CONF_DIR" \
    SYNCHUB_STATE_DIR="$STATE_DIR" \
    SYNCHUB_DRIVE_ROOT="$DRIVE_ROOT" \
    SYNCHUB_HOMES_DIR="$HOMES_DIR" \
    SYNCHUB_SKEL_DIR="$SKEL_DIR" \
    "$SYNCHUB_BIN" "$@"
}

assert_shared_contract() {
    local target="$1"
    local label="$2"

    assert_eq "owner $label es root" "$(stat -c '%U' "$target")" "root"
    assert_eq "group $label es wheel" "$(stat -c '%G' "$target")" "wheel"
    assert_eq "modo $label es 2770" "$(stat -c '%a' "$target")" "2770"

    local acl
    acl="$(getfacl -p "$target" 2>/dev/null)"
    assert_contains "ACL de acceso $label incluye group:wheel:rwx" "$acl" "group:wheel:rwx"
    assert_contains "ACL de acceso $label incluye mask::rwx" "$acl" "mask::rwx"
    assert_contains "ACL de acceso $label incluye other::---" "$acl" "other::---"
    assert_contains "ACL default $label incluye default:group:wheel:rwx" "$acl" "default:group:wheel:rwx"
    assert_contains "ACL default $label incluye default:mask::rwx" "$acl" "default:mask::rwx"
    assert_contains "ACL default $label incluye default:other::---" "$acl" "default:other::---"
}

assert_no_home_or_skel_links() {
    local name="$1"
    local label="$2"

    for dir in "$HOMES_DIR/alice" "$HOMES_DIR/bob" "$SKEL_DIR"; do
        local link="$dir/$name"
        if [[ -e "$link" || -L "$link" ]]; then
            fail "synchub add no debe enlazar ($label): $link"
        else
            pass "sin enlace ($label): $link"
        fi
    done
}

# 1. synchub add crea la carpeta con root:wheel, modo 2770, ACL g:wheel:rwx y ACL default
test_add_contract() {
    [[ -x "$SYNCHUB_BIN" ]] || { fail "synchub no existe o no es ejecutable: $SYNCHUB_BIN"; return; }

    local name="proyectos"
    local target="$DRIVE_ROOT/$name"

    run_synchub add "$name" >/dev/null

    if [[ ! -d "$target" ]]; then
        fail "synchub add no creó $target"
        return
    fi

    assert_shared_contract "$target" "de $name"

    # Usuario en wheel puede escribir sin reparación
    if [[ " $(id -Gn) " == *" wheel "* ]]; then
        local probe="$target/.wheel-write-probe"
        if touch "$probe" 2>/dev/null; then
            pass "usuario de wheel puede escribir en $name recién creada"
            assert_eq "archivo creado hereda grupo wheel" "$(stat -c '%G' "$probe")" "wheel"
            rm -f "$probe"
        else
            fail "usuario de wheel no pudo escribir en $name recién creada"
        fi
    else
        fail "ejecutá las pruebas con un usuario miembro de wheel para verificar escritura directa"
    fi

    # synchub sigue creando STATE_DIR (.sync-state)
    if [[ -d "$STATE_DIR" ]]; then
        pass "synchub crea STATE_DIR ($STATE_DIR)"
    else
        fail "synchub no creó STATE_DIR ($STATE_DIR)"
    fi
}

# 2. synchub add ya no crea enlaces en homes ni en /etc/skel
test_add_does_not_link() {
    assert_no_home_or_skel_links "proyectos" "primera ejecución"
}

# 3. Correr synchub add dos veces no rompe nada (idempotencia)
test_add_idempotent() {
    local name="proyectos"
    local target="$DRIVE_ROOT/$name"

    if run_synchub add "$name" >/dev/null; then
        pass "segunda ejecución de synchub add $name retorna 0"
    else
        fail "segunda ejecución de synchub add $name falló"
        return
    fi

    assert_shared_contract "$target" "tras segunda ejecución"
    assert_no_home_or_skel_links "$name" "segunda ejecución"
}

# 4. synchub status usa sync-status si está instalado, y si no lista objetivos
test_status_with_and_without_sync_status() {
    local out_no_status
    out_no_status="$(PATH="$STUB_BIN:/usr/bin:/bin" run_synchub status 2>&1)"
    assert_contains "status sin sync-status lista objetivo proyectos" "$out_no_status" "proyectos"

    cat > "$STUB_BIN/sync-status" <<'EOF'
#!/usr/bin/env bash
echo "SYNC_STATUS_STUB_OK"
EOF
    chmod +x "$STUB_BIN/sync-status"

    local out_with_status
    out_with_status="$(run_synchub status 2>&1)"
    assert_contains "status con sync-status delega al binario" "$out_with_status" "SYNC_STATUS_STUB_OK"
    rm -f "$STUB_BIN/sync-status"
}

# 5. Fuente assets (--skip-links) y cero uso de modo 2775
test_assets_and_modes() {
    local skip_links_count
    skip_links_count="$(grep -c -- '--skip-links' "$SYNCHUB_BIN" || true)"
    if [[ "$skip_links_count" -ge 2 ]]; then
        pass "synchub usa --skip-links en pull y sync ($skip_links_count ocurrencias)"
    else
        fail "synchub debe usar --skip-links (encontrado: $skip_links_count)"
    fi

    if grep -rn -- '2775' "$SYNCHUB_BIN" "$ROOT_DIR/targets.d" "$ROOT_DIR/systemd" "$ROOT_DIR/udev" 2>/dev/null; then
        fail "se encontró el modo prohibido 2775"
    else
        pass "ningún archivo usa modo 2775"
    fi
}

# 6. targets.d, unidades systemd con Documentation=haku-os/aur-synchub y regla udev
test_companion_assets() {
    local expected_targets=(boveda.conf idalia.conf tries.conf)
    for f in "${expected_targets[@]}"; do
        if [[ -f "$ROOT_DIR/targets.d/$f" ]]; then
            pass "existe targets.d/$f"
        else
            fail "falta targets.d/$f"
        fi
    done

    local expected_units=(synchub@.service synchub@.timer synchub-watch@.service synchub-btrfs-attach.service)
    for u in "${expected_units[@]}"; do
        local unit_path="$ROOT_DIR/systemd/$u"
        if [[ -f "$unit_path" ]]; then
            pass "existe systemd/$u"
            assert_contains "systemd/$u apunta Documentation a haku-os/aur-synchub" \
                "$(cat "$unit_path")" "Documentation=https://github.com/haku-os/aur-synchub"
            if [[ "$u" == *.service ]]; then
                assert_contains "systemd/$u fija Environment=RCLONE_CONFIG=/etc/rclone/rclone.conf" \
                    "$(cat "$unit_path")" "Environment=RCLONE_CONFIG=/etc/rclone/rclone.conf"
                assert_contains "systemd/$u llama /usr/bin/synchub" \
                    "$(cat "$unit_path")" "ExecStart=/usr/bin/synchub "
            fi
        else
            fail "falta systemd/$u"
        fi
    done

    local udev_rule="$ROOT_DIR/udev/99-almacen-btrfs.rules"
    if [[ -f "$udev_rule" ]]; then
        pass "existe udev/99-almacen-btrfs.rules"
        assert_contains "regla udev referencia ALMACEN_BTRFS" "$(cat "$udev_rule")" "ALMACEN_BTRFS"
    else
        fail "falta udev/99-almacen-btrfs.rules"
    fi
}

# 7. v0.2.0: vaughan + bootstrap híbrido 3 pasos, git_ssot en tries, all, watch, status --json y Makefile
test_v020_features() {
    local v2_root="$TMP_ROOT/v020"
    local v2_conf="$v2_root/conf"
    local v2_drive="$v2_root/drive"
    local v2_state="$v2_drive/.sync-state"
    local v2_btrfs="$v2_root/btrfs"
    local v2_bin="$v2_root/bin"
    local v2_log="$v2_root/calls.log"
    mkdir -p "$v2_conf" "$v2_drive/vaughan" "$v2_drive/tries/repo-ok/.git" "$v2_drive/tries/repo-fail/.git" \
        "$v2_drive/idalia" "$v2_drive/boveda" "$v2_drive/uploads-gracie" \
        "$v2_btrfs/vaughan" "$v2_bin"
    printf 'cached\n' > "$v2_btrfs/vaughan/seed.txt"
    printf 'local\n' > "$v2_drive/idalia/song.mp3"
    printf 'secret\n' > "$v2_drive/boveda/k.txt"
    printf 'up\n' > "$v2_drive/uploads-gracie/u.txt"
    : > "$v2_log"

    # Crear copias sandbox de targets.d apuntando a v2_drive (y fixture vaughan para probar modo copy)
    local tf
    for tf in boveda idalia tries; do
        sed "s|/z-drive|${v2_drive}|g" "$ROOT_DIR/targets.d/${tf}.conf" > "$v2_conf/${tf}.conf"
    done
    cat > "$v2_conf/vaughan.conf" <<EOF
name="vaughan"
description="Test fixture copy mode"
local_path="${v2_drive}/vaughan"
cloud_remote="gdrive:vaughan"
local_btrfs_dest="vaughan"
role="master"
cloud_mode="copy"
interval="30min"
boot_delay="10min"
enable_watcher=false
enable_shield=true
empty_folder_shield=true
hybrid_bootstrap=true
enable_btrfs_snapshots=true
btrfs_retention_policy="gfs"
cloud_trash=true
EOF

    # Stubs
    cat > "$v2_bin/rclone" <<EOF
#!/usr/bin/env bash
printf 'rclone %s\n' "\$*" >> "$v2_log"
exit 0
EOF
    cat > "$v2_bin/rsync" <<EOF
#!/usr/bin/env bash
printf 'rsync %s\n' "\$*" >> "$v2_log"
exit 0
EOF
    cat > "$v2_bin/git" <<EOF
#!/usr/bin/env bash
printf 'git prompt=%s %s\n' "\${GIT_TERMINAL_PROMPT:-unset}" "\$*" >> "$v2_log"
if [[ "\$*" == *branch\ --show-current* ]]; then
    echo main
    exit 0
fi
if [[ "\$*" == *repo-fail* ]]; then
    exit 1
fi
exit 0
EOF
    cat > "$v2_bin/btrfs" <<EOF
#!/usr/bin/env bash
printf 'btrfs %s\n' "\$*" >> "$v2_log"
exit 0
EOF
    cat > "$v2_bin/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "$v2_log"
exit 0
EOF
    cat > "$v2_bin/inotifywait" <<EOF
#!/usr/bin/env bash
printf 'inotifywait %s\n' "\$*" >> "$v2_log"
if [[ "\$*" == *" -t "* ]]; then
    exit 2
fi
exit 0
EOF
    chmod +x "$v2_bin"/*

    run_v2() {
        PATH="$v2_bin:$PATH" \
        SYNCHUB_CONF_DIR="$v2_conf" \
        SYNCHUB_STATE_DIR="$v2_state" \
        SYNCHUB_DRIVE_ROOT="$v2_drive" \
        SYNCHUB_BTRFS_MOUNT="$v2_btrfs" \
        SYNCHUB_WATCH_MAX_EVENTS=1 \
        "$SYNCHUB_BIN" "$@"
    }

    # 7a. Escudo carpeta vacía en vaughan: sin TTY devuelve 0 (reposo systemd), con --strict devuelve 2
    if run_v2 sync vaughan </dev/null >/dev/null 2>&1; then
        pass "escudo carpeta vacía sin TTY sale 0 (reposo para systemd)"
    else
        fail "escudo carpeta vacía sin TTY debería salir 0"
    fi
    if run_v2 sync vaughan --strict >/dev/null 2>&1; then
        fail "escudo carpeta vacía con --strict no bloqueó vaughan vacío"
    else
        pass "escudo carpeta vacía con --strict bloqueó vaughan vacío"
    fi

    # 7b. Bootstrap híbrido de 3 pasos en vaughan (--pull)
    : > "$v2_log"
    if run_v2 sync vaughan --pull >/dev/null; then
        local l_restore l_delta l_mirror
        l_restore="$(grep -n "rsync .*${v2_btrfs}/vaughan/ ${v2_drive}/vaughan/" "$v2_log" | head -n1 | cut -d: -f1)"
        l_delta="$(grep -n "rclone copy gdrive:vaughan ${v2_drive}/vaughan .*--skip-links" "$v2_log" | head -n1 | cut -d: -f1)"
        l_mirror="$(grep -n "rsync .*${v2_drive}/vaughan/ ${v2_btrfs}/vaughan/" "$v2_log" | head -n1 | cut -d: -f1)"
        if [[ -n "$l_restore" && -n "$l_delta" && -n "$l_mirror" && "$l_restore" -lt "$l_delta" && "$l_delta" -lt "$l_mirror" ]]; then
            pass "vaughan --pull ejecutó los 3 pasos en orden (Btrfs -> Drive --skip-links -> Btrfs)"
        else
            fail "vaughan --pull no respetó el orden de 3 pasos ($(cat "$v2_log"))"
        fi
    else
        fail "vaughan --pull falló"
    fi

    # 7c. GitHub SSoT en tries: GIT_TERMINAL_PROMPT=0 y fallo parcial no aborta
    : > "$v2_log"
    if run_v2 sync tries >/dev/null 2>&1; then
        local log_txt
        log_txt="$(cat "$v2_log")"
        assert_contains "tries ejecuta git con GIT_TERMINAL_PROMPT=0" "$log_txt" "git prompt=0"
        assert_contains "tries intenta pull en repo-ok" "$log_txt" "repo-ok"
        assert_contains "tries continúa pese a fallo parcial en repo-fail" "$log_txt" "rclone sync ${v2_drive}/tries gdrive:gracie"
    else
        fail "synchub sync tries falló ante error parcial de un repo"
    fi

    # 7d. synchub status --json devuelve los 5 objetivos válidos
    local json_out
    json_out="$(run_v2 status --json)"
    if command -v jq >/dev/null 2>&1; then
        assert_eq "status --json lista 4 objetivos" "$(jq -r '.target_count' <<<"$json_out")" "4"
        assert_contains "status --json incluye vaughan" "$(jq -r '[.targets[].name] | join(",")' <<<"$json_out")" "vaughan"
    else
        assert_contains "status --json incluye vaughan" "$json_out" '"name": "vaughan"'
    fi

    # 7e. synchub all --dry-run --poweroff nunca apaga y recorre los 5 objetivos
    : > "$v2_log"
    run_v2 all --dry-run --poweroff >/dev/null 2>&1 || true
    if grep -q 'systemctl poweroff' "$v2_log"; then
        fail "synchub all --dry-run --poweroff no debe invocar poweroff"
    else
        pass "synchub all --dry-run --poweroff omitió poweroff"
    fi

    # 7f. synchub watch tries dispara sync tras inactividad
    : > "$v2_log"
    if run_v2 watch tries >/dev/null 2>&1; then
        local wlog
        wlog="$(cat "$v2_log")"
        assert_contains "watch ejecuta inotifywait excluyendo .git" "$wlog" "inotifywait"
        assert_contains "watch dispara sync de tries tras inactividad" "$wlog" "rclone sync ${v2_drive}/tries gdrive:gracie"
    else
        fail "synchub watch tries falló"
    fi

    # 7g. synchub all --replica --poweroff CANCELA poweroff si rclone falla
    cat > "$v2_bin/rclone" <<EOF
#!/usr/bin/env bash
printf 'rclone-fail %s\n' "\$*" >> "$v2_log"
exit 7
EOF
    chmod +x "$v2_bin/rclone"
    : > "$v2_log"
    if run_v2 all --replica --poweroff >/dev/null 2>&1; then
        fail "synchub all --replica --poweroff no debe salir 0 cuando rclone falla"
    else
        if grep -q 'systemctl poweroff' "$v2_log"; then
            fail "synchub all --replica --poweroff invocó poweroff pese a fallo de rclone"
        else
            pass "synchub all --replica --poweroff canceló poweroff cuando rclone falló"
        fi
    fi

    # 7h. vaughan modo normal usa rclone copy (nunca borra en Google Drive)
    cat > "$v2_bin/rclone" <<EOF
#!/usr/bin/env bash
printf 'rclone %s\n' "\$*" >> "$v2_log"
exit 0
EOF
    chmod +x "$v2_bin/rclone"
    printf 'data\n' > "$v2_drive/vaughan/item.dat"
    : > "$v2_log"
    if run_v2 sync vaughan >/dev/null 2>&1; then
        assert_contains "vaughan modo normal usa rclone copy" "$(cat "$v2_log")" "rclone copy ${v2_drive}/vaughan gdrive:vaughan"
    else
        fail "synchub sync vaughan falló en modo copy"
    fi

    # 7i. make DESTDIR install instala binario, targets activos y 4 unidades
    local stage="$v2_root/stage"
    if make -C "$ROOT_DIR" DESTDIR="$stage" install >/dev/null; then
        [[ -x "$stage/usr/bin/synchub" \
            && -f "$stage/etc/synchub/targets.d/boveda.conf" \
            && ! -e "$stage/etc/synchub/targets.d/uploads-gracie.conf" \
            && ! -e "$stage/etc/synchub/targets.d/vaughan.conf" \
            && -f "$stage/usr/lib/systemd/system/synchub-watch@.service" ]] \
            && pass "make DESTDIR install instaló binario, boveda.conf y synchub-watch@.service" \
            || fail "make DESTDIR install omitió entregables esperados"
    else
        fail "make DESTDIR install falló"
    fi
}

test_add_contract
test_add_does_not_link
test_add_idempotent
test_status_with_and_without_sync_status
test_assets_and_modes
test_companion_assets
test_v020_features

printf '\nResumen: %d PASS, %d FAIL\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
