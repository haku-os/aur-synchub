DESTDIR ?=
PREFIX ?= /usr

.PHONY: test install

test:
	@./tests/synchub.sh

install:
	install -Dm755 synchub "$(DESTDIR)$(PREFIX)/bin/synchub"
	install -Dm644 targets.d/boveda.conf "$(DESTDIR)/etc/synchub/targets.d/boveda.conf"
	install -Dm644 targets.d/idalia.conf "$(DESTDIR)/etc/synchub/targets.d/idalia.conf"
	install -Dm644 targets.d/tries.conf "$(DESTDIR)/etc/synchub/targets.d/tries.conf"
	install -Dm644 targets.d/uploads-gracie.conf "$(DESTDIR)/etc/synchub/targets.d/uploads-gracie.conf"
	install -Dm644 targets.d/vaughan.conf "$(DESTDIR)/etc/synchub/targets.d/vaughan.conf"
	install -Dm644 systemd/synchub@.service "$(DESTDIR)$(PREFIX)/lib/systemd/system/synchub@.service"
	install -Dm644 systemd/synchub@.timer "$(DESTDIR)$(PREFIX)/lib/systemd/system/synchub@.timer"
	install -Dm644 systemd/synchub-watch@.service "$(DESTDIR)$(PREFIX)/lib/systemd/system/synchub-watch@.service"
	install -Dm644 systemd/synchub-btrfs-attach.service "$(DESTDIR)$(PREFIX)/lib/systemd/system/synchub-btrfs-attach.service"
	install -Dm644 udev/99-almacen-btrfs.rules "$(DESTDIR)$(PREFIX)/lib/udev/rules.d/99-almacen-btrfs.rules"
