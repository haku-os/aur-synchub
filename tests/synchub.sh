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

assert_symlinks() {
    local name="$1"
    local label="$2"
    local target="$DRIVE_ROOT/$name"

    for dir in "$HOMES_DIR/alice" "$HOMES_DIR/bob" "$SKEL_DIR"; do
        local link="$dir/$name"
        if [[ -L "$link" ]]; then
            assert_eq "symlink $link ($label) apunta a $target" "$(readlink "$link")" "$target"
        else
            fail "falta symlink ($label): $link"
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

# 2. synchub add enlaza la carpeta en todos los homes y en /etc/skel
test_add_symlinks() {
    assert_symlinks "proyectos" "primera ejecución"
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
    assert_symlinks "$name" "segunda ejecución"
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
    local expected_targets=(boveda.conf idalia.conf tries.conf uploads-gracie.conf)
    for f in "${expected_targets[@]}"; do
        if [[ -f "$ROOT_DIR/targets.d/$f" ]]; then
            pass "existe targets.d/$f"
        else
            fail "falta targets.d/$f"
        fi
    done

    local expected_units=(synchub@.service synchub@.timer synchub-btrfs-attach.service)
    for u in "${expected_units[@]}"; do
        local unit_path="$ROOT_DIR/systemd/$u"
        if [[ -f "$unit_path" ]]; then
            pass "existe systemd/$u"
            assert_contains "systemd/$u apunta Documentation a haku-os/aur-synchub" \
                "$(cat "$unit_path")" "Documentation=https://github.com/haku-os/aur-synchub"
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

test_add_contract
test_add_symlinks
test_add_idempotent
test_status_with_and_without_sync_status
test_assets_and_modes
test_companion_assets

printf '\nResumen: %d PASS, %d FAIL\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
