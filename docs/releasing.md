# Releasing an update

Readme has no automatic updates yet, so each release is a new download that people install over the old one.
Their books, reading places and settings are kept, because they live outside the app.

## Steps

1. Make the change and try it in the app.
2. Raise the version in `project.yml`, under the Readme target:
   - `MARKETING_VERSION` is what people see, for example `1.1`.
   - `CURRENT_PROJECT_VERSION` is the build number. Raise it by one every release, even for a small fix.
3. Run the tests: `scripts/test.sh`.
4. Build the download: `scripts/package.sh`. It makes a clean `build/Readme.dmg`.
5. Check it: `scripts/check_release.sh`. Quit Readme and eject any Readme disk first, or the check stops.
6. Commit, then mark the release with a tag and push both:
   `git tag v1.1` and `git push origin v1.1`, after the usual `git push`.
   The tag must match `MARKETING_VERSION`.
7. The tag starts the Release workflow on GitHub. It builds the DMG, publishes it as the GitHub release
   for the tag and updates the Homebrew cask. Watch it under the repo's **Actions** tab; details,
   and the steps to do it by hand, are in `docs/homebrew.md`.
   Testers without Homebrew can still be sent the DMG from the release page.

## What testers do

Quit Readme, open the new DMG and drag Readme into Applications, choosing **Replace**.
Readme isn't signed with an Apple developer account yet, so macOS may show the "can't verify" message again.
The steps are in `docs/install.md` (System Settings > Privacy & Security > **Open Anyway**).

## Later

An Apple developer account (paid yearly) removes that message by signing and notarising the app.

## How the app updates itself

It doesn't need the developer account. **Check for Updates…** asks GitHub's API for the latest release
(drafts and prereleases are skipped). **Download Update** starts Readme Updater
(`Readme.app/Contents/Helpers/Readme Updater.app`, built from `Updater/` and `Shared/`), and Readme
stays open. The updater isn't sandboxed and takes no instructions from Readme. It looks up the
release itself and gets it ready while the reader keeps reading: it either runs
`brew fetch --cask readme` (when Homebrew installed the copy in Applications) or downloads
`Readme-<version>.dmg`, checks it against the `.sha256` beside it, mounts it, and checks the app
inside is signed and has the expected identifier and version. Then it asks to restart.
**Restart Now** quits Readme, swaps the app in (or runs `brew upgrade --cask readme`) and opens it
again. **Later** keeps it ready and installs it when Readme next quits, without opening it again.
Any failure leaves the old app in place. So every release needs the DMG and its `.sha256` attached, as `release.yml` does,
and the tag and `MARKETING_VERSION` must agree.

### What the updaters trust

Accepted on Dec 20, 2026, for the Mac and Windows apps: the checksum comes from the same GitHub
release as the download, so it catches a broken download, not a bad release. Anyone who could publish
a release here could have it installed by readers who accept the update. Neither app checks who signed
it. Nothing is downloaded until the reader clicks Download Update.

To close this later, sign each release's version, file name and hash with a key kept outside the
release (ECDSA P-256, which both CryptoKit and .NET have built in), and check it in both apps before
anything runs. Copies from before that stay unprotected until they've updated once.

## Windows

The Windows app ships through the Microsoft Store, which signs it and updates it; there's no
download or updater to look after. Its version follows the Mac's: `MARKETING_VERSION` 1.5 and
`CURRENT_PROJECT_VERSION` 7 make package version 1.5.7.0.

1. Raise the version in `project.yml` as above. Every Store submission needs a higher version than
   the last, so raise `CURRENT_PROJECT_VERSION` even for a Windows-only fix.
2. On Windows, run `powershell -ExecutionPolicy Bypass -File scripts\windows-release.ps1 -Store`.
   It writes the version into `windows/Readme.App/Package.appxmanifest`, runs the Core tests and
   builds `windows/dist/Readme-<version>-x64.msix` and `-arm64.msix`, each with a `.sha256`.
   It stops if the package identity is still the placeholder: the first time, copy it from
   Partner Center as `docs/windows-store-listing.md` describes.
3. Try the x64 package before uploading: with Developer Mode on, register the build's layout
   (`windows/README.md`, "Trying the package before the Store"), open a book, turn a few pages,
   then remove it.
4. Commit the manifest's new version, and tag as for the Mac.
5. In Partner Center, start a new submission, upload both packages on **Packages**, write
   **What's new** on the listing, and submit. Certification usually takes a few days; the Store then
   offers the update to everyone who has Readme.

The Windows workflow (`.github/workflows/windows.yml`, run from the Actions tab) builds the same
two packages as artifacts, for a check that they build on a clean machine.

### The GitHub installers

The tag that releases the Mac app also releases Windows on GitHub: the Release workflow's `windows`
job runs `scripts/windows-installer.ps1` while the Mac job builds the DMG, and once the Mac job has
published the release, `windows-release` adds `Readme-Setup-<version>-x64.exe` and `-arm64.exe`,
each with a `.sha256`, to it.
Nothing else to do. They aren't signed, so SmartScreen asks once before running them
(`docs/install-windows.md`); a code-signing certificate would end that.

### winget

Readme goes into winget as `rajanchavda.Readme`, using the GitHub installers above. After they're on
the release, the Release workflow's `winget` job runs `wingetcreate update` and opens a pull request
to `microsoft/winget-pkgs` for the new version; Microsoft's checks and a moderator merge it, usually
within a few days, and then `winget upgrade` offers it. Nothing to do per release, but it needs:

- **The first version submitted by hand, once** (step by step in `docs/winget-setup.md`). Until `manifests/r/rajanchavda/Readme` exists in
  winget-pkgs the job only warns. On Windows, after a release has its installers:
  1. `winget install Microsoft.WingetCreate`
  2. `wingetcreate new https://github.com/rajanchavda/readme/releases/download/v1.10/Readme-Setup-1.10-x64.exe https://github.com/rajanchavda/readme/releases/download/v1.10/Readme-Setup-1.10-arm64.exe`
  3. Answer its questions: identifier `rajanchavda.Readme`, publisher `Rajan Chavda`, name
     `Readme`, license `Proprietary` (the repo has no LICENSE file; change it if one is added), the short description from the README.
     If it asks per installer, the architectures are x64 and arm64, the type is `inno`, and the
     scope is `user`. Let it submit; it signs in to GitHub and opens the pull request from your account.
  4. Fix anything the winget-pkgs bots comment on. An unsigned installer is allowed, but its first
     review can take longer.
- **The `WINGET_TOKEN` repository secret:** a classic GitHub token with the `public_repo` scope from
  the account that owns the winget-pkgs fork (Settings > Developer settings > Personal access
  tokens). Without it the job warns and the release still succeeds.

If a winget pull request ever fails its checks, fix it by hand with
`wingetcreate update rajanchavda.Readme --version <version> --urls "<x64 url>|x64" "<arm64 url>|arm64" --submit`.

### Chocolatey

Readme goes into Chocolatey as `readme`. The package (`windows/chocolatey/`) holds no installer: it
downloads the GitHub one and checks its SHA-256. After a release has its installers, the Release
workflow's `chocolatey` job packs it, installs and uninstalls it on x64 and ARM64, and submits it; a
Chocolatey moderator then approves it. Nothing to do per release, but the first version is submitted
once from the Actions tab, and it needs the `CHOCOLATEY_API_KEY` secret: `docs/chocolatey-setup.md`
has both. To pack it on a PC, run `scripts\windows-chocolatey.ps1 -Version <version>`.

### Building the installers yourself

To build them yourself, install Inno Setup 6 (`winget install JRSoftware.InnoSetup`) and run
`powershell -ExecutionPolicy Bypass -File scripts\windows-installer.ps1`. Try one before tagging:
run it, open a book from the Start menu entry, double-click an EPUB, then uninstall from
Settings > Apps.
