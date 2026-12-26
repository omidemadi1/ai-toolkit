# Operating Systems and Providers

The setup works on any provider and any supported Linux. Nothing depends on one vendor's API or control panel. The provider only has to give you a Linux server with SSH access.

## Supported systems

| System | Family | Packages | Firewall | Docker install | Updates |
|---|---|---|---|---|---|
| Ubuntu 22.04, 24.04 | debian | apt | ufw | automated (Docker's repository) | unattended-upgrades |
| Debian 12 | debian | apt | ufw | automated (Docker's repository) | unattended-upgrades |
| Fedora (current) | rhel | dnf | firewalld | automated (Docker's repository) | dnf-automatic |
| CentOS Stream, RHEL 9 | rhel | dnf | firewalld | automated (Docker's repository) | dnf-automatic |
| Rocky Linux 9, AlmaLinux 9 | rhel | dnf | firewalld | **manual**: follow docs.docker.com | dnf-automatic |

Anything else (for example Alpine, Arch, openSUSE) is refused by `provision_vps.sh` before it changes anything. If you have one of those, the owner decides whether to switch the server to a supported system or to extend the script.

Rocky and Alma are RHEL-family but are not on Docker's automated list. The script stops short of installing Docker there and tells you where to install it. Rerun the script afterwards to finish the rest.

## Provider checklist (any provider)

Before creating the server:
- **Log in with an SSH key, not a password.** Most providers offer both. Choose the key.
- **Choose a region close to your users.** Changing it later means a new server.
- **Note the public IPv4 address.** You need it for the DNS record and for the backup config.
- **Find the provider's web console.** It's your way back in if SSH access is lost. Know how to open it before you need it.
- **Turn on the provider's cloud firewall, if it has one,** and allow only 22, 80 and 443. This is a second layer. The host firewall is still required, because the host firewall is what protects the server if the cloud rule is changed.
- **Snapshots are optional.** A disk snapshot is not a database backup. Keep the laptop backups from the skill regardless.

## Paste the cloud-init template (optional)

Many providers accept a cloud-init "user data" block when the server is created. `assets/cloud-init.yaml` creates the admin and deploy users with their keys and turns off password login. Replace the placeholder keys with yours before pasting.

Cloud-init does not replace the provisioning script. It only creates the users. Run `provision_vps.sh` afterwards for the firewall, SSH hardening, Docker, and updates.

## What the skill asks you for

1. The system, from `cat /etc/os-release`, or from the provider's panel if you can't log in yet.
2. Your admin public key (the one from your laptop) and the deploy public key (the one CI or your laptop uses to deploy).
3. The domain names for the app, pointed at the server's IPv4 address.
4. Whether you want Docker installed by the script.
