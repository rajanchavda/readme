# Putting Readme on Chocolatey

A one-time setup, all in a browser. When it's done, Windows users can run `choco install readme`, and
later releases are submitted by the Release workflow's `chocolatey` job.

Tick each step as you go.

## 1. Merge the package

- [ ] Merge the pull request that added this file. The **Run workflow** button in step 4 only appears
      once `chocolatey.yml` is on `main`.

## 2. Make a Chocolatey account

- [ ] Register at https://community.chocolatey.org/account/Register and confirm the email address.
      Moderators write to that address, so check that their emails don't go to spam.
- [ ] On your account page, https://community.chocolatey.org/account, show the **API key** and copy it.
      Anyone with it can publish as you, so don't paste it anywhere except step 3.

## 3. Add the key to the repo

- [ ] Signed in to GitHub as **rajanchavda**, open
      https://github.com/rajanchavda/readme/settings/secrets/actions/new. Name: `CHOCOLATEY_API_KEY`.
      Secret: the key. Click **Add secret**.

## 4. Submit the first version

Submitting is public, and **the name `readme` can't be changed afterwards**, only abandoned for a new one.

- [ ] Open https://github.com/rajanchavda/readme/actions/workflows/chocolatey.yml, click **Run
      workflow**, leave the version empty for the latest release, tick **Submit it to Chocolatey after the
      tests**, and run it. It installs and uninstalls the package on x64 and ARM64 first, and
      submits only if both work.

## 5. Ask for the verifier exemption

Chocolatey tries every package on Windows Server 2019. Readme needs Windows 11, so **that check will
fail**, and a moderator has to exempt it. An exemption covers later versions too.

- [ ] Open https://community.chocolatey.org/packages/readme, signed in, go to the version you
      submitted, and add this as a review comment:

  > Readme is a WinUI 3 app that supports only Windows 11 (build 22000 or later), so its installer
  > refuses to run on the verifier's Windows Server 2019. Please exempt this package from
  > verification. Installing and uninstalling is tested on x64 and ARM64 Windows on every submission:
  > https://github.com/rajanchavda/readme/actions/workflows/chocolatey.yml
  > I'm the author of Readme.

- [ ] Answer anything a moderator asks on that page. After 20 days without an answer they send a
      reminder, and 15 days later the package is rejected.
- [ ] If they ask for a change to the package, make it in `windows/chocolatey/`, merge it, and repeat
      step 4 with **the same version number**: Chocolatey wants the same version again, not a new one.

The automatic review will also point out that there's no license link, because the repo has no LICENSE
file. That's a guideline and doesn't block approval. If you add a license, add its address to
`windows/chocolatey/readme.nuspec` as `<licenseUrl>`.

## 6. After it's approved

- [ ] On a Windows 11 PC with Chocolatey, in an administrator PowerShell: `choco install readme`.
- [ ] Tell users about it: add a "With Chocolatey" section to `docs/install-windows.md` and a line to the
      README's Windows section (`choco install readme`, and `choco upgrade readme` to update).
      Claude can do this.

## From now on

Nothing to do per release. Check the **Chocolatey** job in the release's run on the **Actions** tab:

- **Green, no warning:** the new version is submitted. A moderator approves each one until
  Chocolatey marks the package as trusted.
- **Warning "CHOCOLATEY_API_KEY is not set":** step 3 is missing.
- **Warning "has not approved a first version":** once step 5 is through, submit the skipped version
  with step 4.
- **Red:** open it to see which part failed. If it was the submission, check the key (step 3), then
  submit that version with step 4.

The release itself, Mac and Windows, is never held up by Chocolatey.
