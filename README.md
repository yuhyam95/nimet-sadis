# NiMet-SADIS

Next.js application for browsing NiMet SADIS products. Production runs directly on the VM under `systemd`, with Nginx as the reverse proxy and MongoDB installed on the host or supplied as a managed service.

## Local development

Create `.env.local` with at least:

```dotenv
MONGODB_URI=mongodb://localhost:27017/nimet_sadis_db
DB_NAME=nimet_sadis_db
```

Then run `npm ci` followed by `npm run dev`. The development server listens on <http://localhost:9002>.

## VM requirements

- Ubuntu 20.04/22.04/24.04 or Debian 12 VM.
- DNS for the production hostname pointing to the VM.
- Inbound TCP 80 and 443; SSH limited to trusted administration networks where possible.
- A non-root deployment account that GitHub Actions can access over SSH.

## First VM setup

Copy the `deploy` directory to the VM using the same non-root account that CI will use, then run:

```sh
cd deploy
chmod 700 setup-vm.sh enable-tls.sh deploy.sh
sudo DOMAIN=sadis.nimet.gov.ng ./setup-vm.sh
```

The setup installs Node.js 22, Nginx, Certbot, MongoDB 8.0 Community Edition, and supporting packages. It creates a localhost-only MongoDB application user with a generated password, stores it in `/etc/nimet-sadis.env`, creates the locked-down `nimet-sadis` service account, installs the `systemd` unit, prepares `/opt/nimet-sadis`, and grants the deployment account only the service commands required by the release script.

To use an existing or managed MongoDB instead, skip local MongoDB installation:

```sh
sudo DOMAIN=sadis.nimet.gov.ng INSTALL_MONGODB=0 MONGODB_URI='mongodb+srv://...' ./setup-vm.sh
```

After DNS points to the VM and TCP 80/443 are open, enable HTTPS:

```sh
sudo DOMAIN=sadis.nimet.gov.ng EMAIL=operations@example.gov ./enable-tls.sh
```

Verify that `/etc/nimet-sadis.env` contains the expected `MONGODB_URI`. The generated local password is URI-safe; externally supplied credentials containing reserved URI characters must be URL-encoded.

The `nimet-sadis` service account must also have read and directory-traversal permission for `/home/nimet/SADIS-Visualization/Latest_Outputs` (or whichever local product paths are configured). Grant the narrowest read-only permissions appropriate for the VM.

## GitHub configuration

For a VM that was configured manually, prepare the deployment account once (replace `deploy` if needed):

```sh
sudo install -d -o deploy -g deploy -m 755 /opt/nimet-sadis
sudo install -d -o deploy -g deploy -m 755 /opt/nimet-sadis/releases /opt/nimet-sadis/incoming
sudo chown deploy:deploy /opt/nimet-sadis

sudo tee /etc/sudoers.d/nimet-sadis-deploy >/dev/null <<'EOF'
deploy ALL=(root) NOPASSWD: /usr/bin/systemctl restart nimet-sadis.service, /usr/bin/systemctl stop nimet-sadis.service, /usr/bin/systemctl status nimet-sadis.service --no-pager, /usr/bin/journalctl -u nimet-sadis.service --no-pager -n 100
EOF
sudo chmod 440 /etc/sudoers.d/nimet-sadis-deploy
sudo visudo -cf /etc/sudoers.d/nimet-sadis-deploy
```

Create a dedicated SSH key for GitHub Actions and add only its public key to `/home/deploy/.ssh/authorized_keys`. Do not reuse a personal administrator key.

Add these repository or `production` environment secrets:

- `VM_HOST`: VM hostname or IP.
- `VM_USER`: deployment account created or selected during VM setup.
- `VM_SSH_KEY`: private deployment key.
- `VM_KNOWN_HOSTS`: pinned host-key entry obtained from a trusted network and fingerprint-verified.
- `VM_SSH_PORT`: optional; defaults to 22.

Pushes to `main` build a standalone release, upload it over SSH, atomically switch `/opt/nimet-sadis/current`, restart the `systemd` service, verify `/api/health`, and restore the previous release if verification fails.

## Operations

```sh
sudo systemctl status nimet-sadis
sudo journalctl -u nimet-sadis -f
sudo nginx -t
curl --fail http://127.0.0.1:3000/api/health
```

Application releases are stored in `/opt/nimet-sadis/releases`. Runtime secrets stay outside the release in `/etc/nimet-sadis.env`.

## Pre-launch security note

The existing application authorizes protected pages using a client-created `localStorage` value and does not enforce authentication in middleware. The deployment mechanism is ready, but the application should not be exposed to untrusted users until authentication and server-side authorization use verified, HTTP-only sessions.
