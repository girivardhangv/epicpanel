<h1 align="center">EpicPanel</h1>

<p align="center">
  A self-hosted control panel for managing Linux hosting.
</p>

<p align="center">
  <a href="https://github.com/girivardhangv/epicpanel/releases/latest">Latest release (v1.0.3)</a>
  · <a href="https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh">Installer</a>
  · <a href="https://github.com/girivardhangv/epicpanel/issues">Get help</a>
</p>

EpicPanel brings common hosting work—servers, websites, domains, certificates, databases, and backups—into one place. You run it on infrastructure you control and choose which Linux servers to manage.

## Install EpicPanel

### Before you begin

- Use a supported Linux server with administrator access (Ubuntu 22.04+, Debian 12+, Rocky Linux / AlmaLinux 9+). Check the release notes before installing.
- For a public HTTPS address, point a domain **A** record (and **AAAA** if reachable over IPv6) to your server.
- Allow inbound TCP ports **80** and **443** through your server and cloud firewalls when using a public domain and Let's Encrypt.

### Install the control panel

Replace `panel.example.com` with your own public DNS name, then run:

```sh
curl -fsSL https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh | sudo bash -s -- \
  --domain panel.example.com \
  --letsencrypt
```

When the installer finishes, open the HTTPS address and complete browser setup using the one-time setup code shown during installation.

### Add a Linux server

In EpicPanel, open **Servers** and choose **Add server** to generate a single-use node registration command.

## Downloads

- [Browse all releases](https://github.com/girivardhangv/epicpanel/releases)
- [Latest stable release (v1.0.3)](https://github.com/girivardhangv/epicpanel/releases/tag/v1.0.3)
- [Download the installer](https://raw.githubusercontent.com/girivardhangv/epicpanel/main/get/install.sh)
- [Open an issue](https://github.com/girivardhangv/epicpanel/issues)
