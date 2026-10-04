# TBlog install bundle -- Ubuntu 26.04

This folder installs TBlog on a fresh **Ubuntu 26.04** server, served by
Apache2 and mod_wsgi, with a Let's Encrypt HTTPS certificate, optional custom
domains for individual blogs, extra themes, and user accounts with two-factor login.

| File | What it is |
|---|---|
| `tblog-install.sh` | The installer. Walks you through every step, or runs one step at a time. |
| `../common/tblog_v<version>.tar.gz` | TBlog itself (the program and Apache templates) with just the simple built-in **default** theme. |
| `../common/tblog_themes_v<version>.tar.gz` | Every other theme (circuit, holiday, horizon, newspaper, pets, recipe, skyline, today) as ready-to-import bundles, plus a copy of `LICENSE.md`. Optional: only needed if you want those themes. |
| `README.md` | This guide. |
| `../LICENSE.md` | The licence. **Please read it** -- see "Licence" below. |

The tarballs and the licence are shared by every platform, so they live one
level up (`install/common/` and `install/LICENSE.md`). Keep the whole `install`
folder together; the script finds the tarballs in `../common` and checks each
tarball's checksum before using it.

## What you need first

* A server running Ubuntu 26.04 (a small VPS is plenty), with an account that
  can use `sudo`.
* A **domain name** you control, for example `blog.example.com`, with the
  ability to add DNS records.
* Ports **80 and 443** reachable from the internet (needed for Let's Encrypt).
* An email address for Let's Encrypt expiry notices.

## Quick start

Copy the `install` folder to the server, then:

```bash
tar -tzf tblog_v*.tar.gz >/dev/null && echo "tarball OK"   # optional sanity check
chmod +x tblog-install.sh
./tblog-install.sh
```

With no arguments the script goes through all six stages, showing what looks
done already and asking before each one. It **asks for administrator rights
itself**: it re-runs itself with `sudo`, which asks for *your own* password
(if `sudo` is missing it falls back to `su` and the root password).

## The stages (and their switches)

Each stage can also be run alone. Each one asks for what it needs and **checks
that the earlier stages it depends on really happened**; if not, it explains and
stops without changing anything.

| Stage | Switch | What it does |
|---|---|---|
| 1 | `--01-install` (`-1`) | Installs Apache2, mod_wsgi, Python and tools; creates the `tblog` system user; unpacks TBlog into `/opt/tblog`; creates a Python virtual environment and installs dependencies; generates `instance/tblog.cfg` with a fresh `SECRET_KEY`; creates the database and installs the bundled themes. Run it again later with a newer bundle to **upgrade** (your data, installed themes and config are kept). |
| 2 | `--02-apacheconfig` (`-2`) | Asks for your main domain name, installs the Apache virtual host and mod_wsgi daemon config, enables them, opens the firewall if `ufw` is active, checks the config and reloads Apache. |
| 3 | `--03-letsencrypt` (`-3`) | Checks DNS, asks for your email, installs certbot, obtains a certificate for the main domain (and any custom domains already configured), switches on the HTTP to HTTPS redirect and secure cookies. |
| 4 | `--04-customdomain` (`-4`) | Gives one blog its own domain name(s): registers them with the blog, adds them to Apache, and extends the certificate. |
| 5 | `--05-adduser` (`-5`) | Creates users: username, optional admin rights, blog title, password, then shows a 2FA QR code to scan. Every new user's blog starts with a published **Welcome** post. |
| 6 | `--06-themes` (`-6`) | Installs themes into the shared theme library from the themes tarball, or from a file you name. See "Stage 6" below. |

Other switches: `--status` (what looks done), `--all` (same as no arguments),
`-h` / `--help`, `-V` / `--version`. Short forms such as `-3` and the long forms
such as `--03-letsencrypt` (or `-03-letsencrypt`) all work, and several can be
given in one go: `./tblog-install.sh -2 -3`.

## Step by step

### Stage 1 -- install

Nothing to enter except confirmations. It takes a few minutes (package and
Python downloads). Everything lives in `/opt/tblog`:

* `instance/` -- the database (`tblog.db`), uploads and `tblog.cfg` (secret key
  and settings). **This is your data: back it up.**
* `themes_store/` -- the shared theme library.
* `venv/` -- the Python environment.

### Stage 2 -- Apache

Enter the domain you want TBlog on (the *main address*; login and admin pages
live here). Create the DNS record **before or soon after**: an `A` (and, if the
server has IPv6, `AAAA`) record for that name pointing at the server's public
IP. At the end the script tests TBlog locally and tells you whether DNS already
resolves.

### Stage 3 -- Let's Encrypt

DNS must resolve to this server and port 80 must be open. You are asked for an
email address and to accept the Let's Encrypt Subscriber Agreement. You can
first try the Let's Encrypt **test** service (no rate-limit risk; browsers will
not trust that certificate), then run stage 3 again for the real one. Renewal is
automatic (certbot installs a timer); stage 3 prints it so you can see it.

### Stage 4 -- custom domain for a blog

By default every blog lives under the main address (`https://blog.example.com/u/<slug>/`).
Stage 4 lets a blog answer on its own name instead, such as
`https://recipes.example.org/`.

1. Create DNS records for the new name: an `A`/`AAAA` record to this server,
   or a `CNAME` to the main domain.
2. Run `./tblog-install.sh -4`, pick the blog slug (normally the username) and
   give up to three names (the first is the primary).
3. Say yes to extending the certificate. Wildcard names are **not** supported
   this way; list each name.

Notes: logins always happen on the main address, so a blog's owner edits from
`https://blog.example.com/...`. The user's `DOMAIN-MAPPING.md` in `/opt/tblog`
explains the details. You can run stage 4 any number of times, for any number
of blogs.

### Stage 5 -- users

Account creation is deliberately done only here on the server, never over the
web. For each user you give a username, say whether they are an administrator
(admins manage the shared theme library -- make the **first** account an admin),
optionally set a blog title, then choose a password (8+ characters). The
terminal shows a QR code: scan it with an authenticator app, confirm the code
works, then press Enter so the script **deletes the saved QR image** (it holds the
2FA secret). Then log in at `https://<your domain>/auth/login`.

### Stage 6 -- more themes

A fresh install has only the simple **TBlog Default** theme. Run
`./tblog-install.sh -6` to add the rest: it finds `tblog_themes_v<version>.tar.gz`
in `../common`, verifies it, lists the bundles inside and asks whether to
install all of them or to choose. Installed themes go into the shared
**library**; each user then adds the ones they like to their own blog from the
Themes page. Running it again with a newer themes tarball upgrades them in place.

The same stage installs your own themes if you name a file:

```bash
./tblog-install.sh -6 /path/to/my-themes.tar.gz   # a tarball containing theme .zip bundles
./tblog-install.sh -6 /path/to/one_theme.zip      # a single theme bundle
```

The themes tarball carries the same licence as TBlog (`LICENSE.md`).

More account commands (list, reset password or 2FA, disable, delete) are in
`/opt/tblog/USER-MANAGEMENT.md`; run them with
`sudo /opt/tblog/bin/tblog-admin <command>`.

## Upgrading

Download or copy a newer bundle folder, then `./tblog-install.sh -1` (and `-6` to refresh the extra themes). The new
program files replace the old; `instance/`, `themes_store/` and the venv are
kept; bundled themes are refreshed and Apache is reloaded if it is configured.
Stages 2-5 do not need repeating.

## Troubleshooting

* `./tblog-install.sh --status` shows what looks done.
* Apache errors: `sudo tail -n 50 /var/log/apache2/tblog_error.log`.
* Certificate fails: check DNS (`getent hosts your.domain`), that ports 80/443
  are open, and Let's Encrypt rate limits.
* Edit settings (for example to rotate logging, or to see all options) in
  `/opt/tblog/instance/tblog.cfg`; then `sudo systemctl reload apache2`.
* Uninstalling is manual: `sudo a2dissite tblog`, `sudo rm -rf /opt/tblog` (this
  **deletes your data**), `sudo userdel tblog`.

## Platform notes and honesty about testing

This bundle targets Ubuntu 26.04 with the packages `apache2`,
`libapache2-mod-wsgi-py3`, `python3-venv`, `python3-pil`, `certbot` and
`python3-certbot-apache`. If your system differs, the script warns before
continuing. The script has been syntax-checked, but each stage should be tried
on a throw-away server before you rely on it.

## Licence

TBlog is free to use, but it is **mandatory** that any modified version always
installs the Welcome post, with its charity links, for every user it creates,
and no derivative of TBlog may be used commercially. The full text is in
`LICENSE.md` (in the folder above this one).

## For people building other platform bundles

Other operating systems live in sibling folders (`install/<platform>/`), each
with its own `tblog-install.sh` and `README.md`; the tarballs (`install/common/`)
and `install/LICENSE.md` are shared. `tblog-install.sh` is split into a **platform layer**
(package manager, package names, Apache file locations and commands, firewall,
certbot) and a generic **stage layer**; a new platform is a copy of the script
with only the platform layer rewritten. All platform bundles carry the same
version number. Build with `scripts/tblog-build-install-bundle.sh`.
