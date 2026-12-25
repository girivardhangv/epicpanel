<h1 align="center">EpicPanel</h1>

<p align="center">
  A self-hosted control panel for managing Linux hosting.
</p>

<p align="center">
  <a href="https://github.com/girivardhangv/epicpanel/releases/latest">Latest release</a>
  · <a href="https://get.epicpanel.tech/get/install.sh">Installer</a>
  · <a href="https://github.com/girivardhangv/epicpanel/issues">Get help</a>
</p>

EpicPanel brings common hosting work—servers, websites, domains, certificates, databases, and backups—into one place. You run it on infrastructure you control and choose which Linux servers to manage.

## Install EpicPanel

### Before you begin

- Use a supported Linux server with administrator access. The current installer supports Ubuntu 22.04 or newer, Debian 12 or newer, and Rocky Linux or AlmaLinux 9 or newer. Check the latest release notes before installing.
- For a public HTTPS address, choose a domain you control and point its DNS **A** record to the server. Add an **AAAA** record only if the server is reachable over IPv6.
- Allow inbound TCP ports **80** and **443** through your server and cloud firewalls when using a public domain and Let's Encrypt.

### Install the control panel

Replace `panel.example.com` with your own public DNS name, then run the official installer on the control panel server:

```sh
curl -fsSL https://get.epicpanel.tech/get/install.sh | sudo bash -s -- \
  --domain panel.example.com \
  --letsencrypt
```

When the installer finishes, open the HTTPS address and complete the browser setup using the one-time setup code shown during installation.

### Add a Linux server

In EpicPanel, open **Servers** and choose **Add server**. Follow the instructions shown in the panel on the Linux server you want to manage.

## Downloads

- [Browse all releases](https://github.com/girivardhangv/epicpanel/releases)
- [Download the current installer](https://get.epicpanel.tech/get/install.sh)
- [Open an issue](https://github.com/girivardhangv/epicpanel/issues)

## Authors & Contributors

- **Bhojaraju Girivardhan** ([@girivardhangv](https://github.com/girivardhangv))
- **Kaluburigi Charan** ([@charan-charm](https://github.com/charan-charm))

## License

Proprietary Free-to-Use Binary License (All Rights Reserved) — see [LICENSE](LICENSE).

Precompiled releases are free to install and run on servers you own or manage. Source code remains private and proprietary; redistribution or reverse engineering is not permitted without written permission. Third-party runtimes and tools remain subject to their respective open-source licenses.
