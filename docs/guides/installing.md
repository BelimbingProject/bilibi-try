# Installing a release

Install the same tested release on Staging and Production.

## First install on a public trial server

On a trusted workstation, get a current Sigstore trusted root with `gh attestation trusted-root > trusted-root.jsonl`. Copy that file and `scripts/verify-public-provenance.py` from this reviewed application checkout to the server separately from the release assets. The server needs Python 3.11 or newer, the Python Snappy package (`sudo apt install python3-snappy` on Ubuntu), and a current GitHub CLI from the [official package repository](https://github.com/cli/cli/blob/trunk/docs/install_linux.md). The CLI uses the transferred trust root and the public GitHub attestation bundles without a GitHub login.

Download the server tools, application archive and installer from the chosen GitHub release. Set `tag` to its exact setup tag and verify the server tools before extraction.

```sh
tag=setup-vX.Y.Z
python3 verify-public-provenance.py bilibi-server-tools.tar.gz \
  --repo BelimbingProject/bilibi-try --repo-id 1462459642 \
  --tag "$tag" --trusted-root trusted-root.jsonl
```

After verification succeeds, install the trusted root and extract the tools into an empty directory.

```sh
sudo install -D -m 0644 trusted-root.jsonl /etc/bilibi/attestation-trusted-root.jsonl
mkdir server-tools
tar -xzf bilibi-server-tools.tar.gz -C server-tools
```

Use the packaged `server-tools/scripts/install-server.sh` and follow the [Platform server installation guide](https://github.com/BelimbingProject/bilibi/blob/main/docs/server-install.md#the-short-version). Pin the trial's release trust once with `trust production --github --repo BelimbingProject/bilibi-try --repo-id 1462459642 --minimum-tag "$tag"`, then pass `--tag "$tag"` to the `release` and `installer` commands. The trial's packaged tools verify each artifact against the same repository number, signing workflow, tag and trusted root.

`trust` accepts only `setup-vX.Y.Z` tags, so the minimum tag is the newest official release, not a nightly. The trial server's nightly updater (`scripts/trial/bilibi-try-nightly.sh`, installed as `/usr/local/sbin/bilibi-try-nightly`) checks that the pinned trust accepts the nightly it is about to install, and stops before changing anything when it does not.

The public verifier also accepts `nightly-YYYY-MM-DD` for this trial repository and repository number. Use the exact tag and the corresponding archive; a nightly is a prerelease, while the latest official release remains a `setup-v` release. The Platform's release trust compares tags as `setup-vX.Y.Z`, so it does not yet accept a nightly tag: the updater installs a nightly only when the pinned trust accepts it, and otherwise reports why and leaves the running release in service.

When `BILIBI_TRIAL_LOCAL_ONLY=1`, the updater makes no GitHub download. It installs a nightly built offline from local mirrors by `scripts/trial/build-local-nightly.sh`, delivered to the host inbox by `scripts/trial/deliver-local-nightly.sh`, and verifies it against an operator-signed proof and the trial operator trust policy instead of the public provenance check.

### Keeping the trial site current

Every day at 06:00 Kuala Lumpur time the trial site gets a new build when the Platform or any Domain in `setup.toml` has commits the installed build does not contain. When nothing changed it does nothing.

- **The daily run** is `bilibi-try-update.timer` (an operator user unit on Omar). It runs `scripts/trial/update-local-nightly.sh` from the deployed checkout `~/repo/BelimbingProject/try-local-build`. The script refreshes the mirrors, then compares the commits a build would take now (`scripts/trial/source-state.py`) with the ones the installed build was made of. It compares commits, never tag names, so an earlier build of the same day cannot stop it.
- **When they differ** it warms the dependencies, builds and signs a nightly, and starts `bilibi-try-nightly.service`, which delivers the newest ready build. Before it changes anything, the trial VM's updater backs up the database, and it rolls back on failure. It never resets the data.
- **Update at once:** `systemctl --user start bilibi-try-update.service` runs the same check right away.
- **Tags** are `nightly-YYYY-MM-DD-HHMM`, the Kuala Lumpur minute the build started, so a day can have several builds. The build, the delivery and the VM updater all refuse a tag dated ahead of real time, and the build takes only the current minute. A local install refuses an untimed tag. This needs a Platform whose release trust accepts timed nightly tags (BelimbingProject/bilibi#992).
- **Failures** raise the daily alert. A failed build alerts through `bilibi-try-update-alert.service`, a failed install through the trial host's `bilibi-try-nightly-alert.service`. The next run tries again.
- **State** lives in `~/.local/state/bilibi-try-build`. `ready/<tag>` holds the newest three builds, each with its `sources`. `installed` holds the tag now on the site and its sources.

Install or update it on Omar after a change here is merged:

```sh
git -C ~/repo/BelimbingProject/try-local-build pull --ff-only
cp ~/repo/BelimbingProject/try-local-build/scripts/trial/systemd/bilibi-try-update{.service,.timer,-alert.service} ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now bilibi-try-update.timer
sudo install -m 0755 ~/repo/BelimbingProject/try-local-build/scripts/trial/deliver-local-nightly.sh /usr/local/sbin/bilibi-try-deliver-local-nightly
```

Copy `scripts/trial/bilibi-try-nightly.sh` to the VM's `/usr/local/sbin/bilibi-try-nightly`, and the Platform's `scripts/lib/release-proof.py` to its `/usr/local/lib/bilibi-try-nightly/release-proof.py`. The daily unit replaces the 05:00 mirror refresh, the old 06:00 build unit and the 08:00 `bilibi-try-nightly.timer`; keep those disabled.

## Install a release

Set the Software page's **GitHub repository** setting to your own application repository, for example `your-company/my-bilibi`. The server reads its releases from that repository.

Download the `bilibi-setup-v1.0.0-x86_64-unknown-linux-gnu.tar.gz` asset from your own repository. Download `SHA256SUMS` too. The server checks both the SHA-256 and GitHub build provenance from your repository's `.github/workflows/release.yml` before it unpacks the archive. A damaged file, a hand-uploaded replacement or an asset built by another workflow is refused and the running release stays in service.

On the target Bilibi instance, open **Software → Releases**, upload that archive, review it, and confirm the install with a fresh 2FA code. Keep the same downloaded archive for Staging and Production. The existing installer handles backup, migration, switching, health checks, recovery and Undo.

GitHub's automatic **Source code** archives are not installable releases. The separate `bilibi-installer-x86_64-unknown-linux-gnu` and `bilibi-server-tools.tar.gz` assets are for initial server setup or deliberate administrator upgrades. Verify each one with `gh attestation verify`, the application repository, its `.github/workflows/release.yml` and the exact setup tag before running it; the Platform server-installation reference gives the complete command. Ordinary application installs do not update the shared installer.

An uploaded file must carry valid GitHub build provenance too. Set and accept the application repository on the Software page before uploading; a private repository also needs its read token. If verification fails, download the asset from the release again or inspect the failed **Release setup** run. Do not bypass the check or rebuild on the server.

## Where to go next

[Settings](settings.md) explains each instance’s configuration. The Platform’s [server installation reference](https://github.com/BelimbingProject/bilibi/blob/main/docs/server-install.md) covers a fresh server and its [Software reference](https://github.com/BelimbingProject/bilibi/blob/main/apps/base/software/README.md) covers install and Undo.
