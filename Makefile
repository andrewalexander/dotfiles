# `make sync` copies this machine's configs to where they take effect; then
# `sudo nixos-rebuild switch` (NixOS) and `home-manager switch`.
# On the Macs, `make brew` installs the Brewfile's apps.
HOST := $(shell hostname -s)
HM   := $(HOME)/.config/home-manager

sync:
ifeq ($(shell uname),Darwin)
	mkdir -p $(HM) && cp home.nix $(HM)/home.nix
else ifeq ($(HOST),ye-olde-framework12)
	sudo cp nixos-configuration.nix /etc/nixos/configuration.nix
	sudo cp nixos-common.nix /etc/nixos/nixos-common.nix
	sudo rm -rf /etc/nixos/patches /etc/nixos/pkgs
	sudo cp -r patches pkgs /etc/nixos/
	mkdir -p $(HM) && cp home.nix plasma.nix $(HM)/
else ifeq ($(HOST),ye-olde-server)
	sudo cp nixos-server-configuration.nix /etc/nixos/configuration.nix
	sudo cp nixos-common.nix nixos-server-private.nix /etc/nixos/
	sudo rm -rf /etc/nixos/sites
	sudo cp -r sites /etc/nixos/
	mkdir -p $(HM) && cp home.nix $(HM)/home.nix
	rm -f $(HM)/plasma.nix
else
	@echo "make sync: no config for $(HOST)" && exit 1
endif
	rm -f $(HM)/home-common.nix

# Installs what's missing from the Brewfile; leaves installed apps alone.
brew:
	brew bundle --file=Brewfile --no-upgrade

# One-time, on a fresh Mac.
init-mac: brew
	curl --proto '=https' --tlsv1.2 -L https://nixos.org/nix/install | sh -s -- --no-daemon
	sudo nix-channel --add https://github.com/nix-community/home-manager/archive/master.tar.gz home-manager
	sudo nix-channel --update
	nix-shell '<home-manager>' -A install
	home-manager switch

# Checks whether the iReal Pro vendor .deb has moved, and if so regenerates
# pkgs/irealpro with app2nix, re-applies the local patch, builds, syncs and
# switches. Not part of `sync`: it reaches out to the network.
update-irealpro:
	@pkgs/irealpro/update.sh

.PHONY: sync brew init-mac update-irealpro
