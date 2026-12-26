# Hardening: What Each Setting Does

`provision_vps.sh` applies these settings. This page explains them, and how to undo them if you lock yourself out.

## SSH

| Setting | Effect | Why |
|---|---|---|
| `PasswordAuthentication no` | Only keys work | Passwords are what bots guess |
| `PermitRootLogin no` | Root can't log in over SSH | Use the admin user, then `sudo` |
| `AllowUsers deploy admin` | Only the named users may log in | A forgotten account can't be used |
| `MaxAuthTries 3` | Three wrong attempts per connection | Limits guessing |
| `X11Forwarding no` | No graphical forwarding | Not needed on a server |

The settings go in `/etc/ssh/sshd_config.d/10-hardening.conf`. The script runs `sshd -t` and rolls the file back if the config is invalid. It then checks the effective values with `sshd -T`.

**Lockout rule:** before you close your current session, open a new one as the admin user and as the deploy user. If either fails, do not close the session you still have.

**If you add a user later,** add it to `AllowUsers`, or that user will be refused.

## Firewall

Only 22, 80 and 443 accept traffic. Docker publishes ports through its own firewall rules, which bypass ufw and firewalld. The rule that matters: never publish the database or the app's internal port. Only the reverse proxy publishes 80 and 443.

## Updates

Security updates install automatically (unattended-upgrades on Debian and Ubuntu, dnf-automatic on the RHEL family).

Kernel and system library updates need a reboot. Schedule a reboot window every month or two, and reboot with the app's health checks in mind: check `docker compose ps` after the server comes back.

## Optional: fail2ban

Not required with keys-only SSH. Add it only if the logs fill with noise you care about. It bans IP addresses that fail repeatedly.

## Recovering access if you lock yourself out

1. Open the provider's web console (the one you noted in the checklist). It doesn't use SSH.
2. Log in as the admin user, or use the provider's rescue or recovery mode if you can't.
3. Remove the drop-in: `sudo rm /etc/ssh/sshd_config.d/10-hardening.conf`.
4. Reload SSH: `sudo systemctl reload ssh` (or `sshd` on RHEL-family systems).
5. Fix the problem, then rerun `provision_vps.sh`.

Keep a copy of the admin key in your password manager. Your laptop's key is the only way in, so losing the laptop with no copy of the key can lock you out too.

## Time

Keep the clock synchronized (systemd-timesyncd or chrony, which most images ship with). Certificates, logs, and backup timestamps all depend on it. `check_vps.sh` reports whether it is synchronized.
