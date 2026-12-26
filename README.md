# aur-synchub

Producto `synchub` del dúo de sincronización (paquete Arch: `haku-os/aur-synchub-arch`).

Parte de la copia instalada en `assets/system/` de `rf-2027/PJ-NIRI-rf-omarchy-workstation` (la variante con `--skip-links`).

## Contenido

- `synchub`: CLI declarativo de sincronización y administración de objetivos. `synchub add <nombre>` crea `/z-drive/<nombre>` con contrato compartido (`root:wheel`, modo `2770`, ACL `g:wheel:rwx`, `m::rwx`, `o::---` y ACL default equivalente). Los enlaces en `/home/*` y `/etc/skel` los deja el dúo de carpetas, no `synchub add`.
- `targets.d/`: definiciones declarativas `boveda.conf`, `idalia.conf`, `tries.conf`, `uploads-gracie.conf`.
- `systemd/`: `synchub@.service`, `synchub@.timer`, `synchub-btrfs-attach.service` (con `Documentation=https://github.com/haku-os/aur-synchub`).
- `udev/`: `99-almacen-btrfs.rules`.
- `tests/synchub.sh`: pruebas de integración sobre el sistema de archivos real usando rutas aisladas.

## Contrato de permisos

Las carpetas creadas por `synchub add` cumplen:

- Propietario/grupo: `root:wheel`
- Modo: `2770` (nunca `2775`)
- ACL de acceso: `group:wheel:rwx`, `mask::rwx`, `other::---`
- ACL default: `default:group:wheel:rwx`, `default:mask::rwx`, `default:other::---`

`synchub` sigue creando `/z-drive/.sync-state` y las carpetas de `pull`/réplica; el contrato sobre esas carpetas lo aplica el dúo de carpetas (`shared_dir`). Los enlaces de home y de `/etc/skel` hacia `/z-drive/<nombre>` también los deja ese dúo.

## Pruebas

```sh
make test
```

Requiere `setfacl`, `getfacl`, grupo `wheel` y `sudo` (se ejecuta contra un directorio temporal aislado y no modifica `/z-drive`, `/home/*`, `/etc/skel` ni `systemd`).

## Variables de entorno (solo para aislamiento/pruebas)

- `SYNCHUB_CONF_DIR` (default: `/etc/synchub/targets.d`)
- `SYNCHUB_STATE_DIR` (default: `/z-drive/.sync-state`)
- `SYNCHUB_EXCLUDE_FILE` (default: `/etc/rclone/exclusiones-sync.txt`)
- `SYNCHUB_DRIVE_ROOT` (default: `/z-drive`)
- `SYNCHUB_HOMES_DIR` (default: `/home`)
- `SYNCHUB_SKEL_DIR` (default: `/etc/skel`)
