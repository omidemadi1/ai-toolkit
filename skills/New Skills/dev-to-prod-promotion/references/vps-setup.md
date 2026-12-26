# VPS Setup

Server setup has moved to its own skill: `vps-server-setup`. It covers any provider and any supported OS, the deploy and admin users, key-only SSH, the firewall, Docker, automatic updates, the HTTPS proxy layout, and laptop backups with restore tests.

Run it before the first deploy. It creates the layout this skill expects: `/srv/app`, the deploy user, and `secrets/` at mode 600.
