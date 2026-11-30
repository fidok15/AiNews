# Security

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's private vulnerability reporting:
open the repository's **Security** tab and choose **Report a vulnerability**. Do not open a
public issue or pull request for a vulnerability. There is no email address for reports.

Say what is affected, how to reproduce it, and what an attacker gains. You get an answer
in the advisory thread; a fix is released as a new version, and the advisory is published
once the fix is out.

## Scope

- The menu bar app (`AiNewsBar`) and the `ainews` command line tool, including how they
  read remote text from the sources, store it and open links.
- The installer, `scripts/install.sh`, also when run as `curl ... | sh`.
- The updater: `ainews update`, `ainews install` and Check for app updates in the app.
- The release path: `.github/workflows/release.yml` and `scripts/release.sh`.

Out of scope: the sources themselves (the feeds and sites AiNews reads), GitHub's own
infrastructure, and attacks that need someone who can already change this repository or
its owner's GitHub account (see below).

## Trust model

- The build is not signed with an Apple Developer ID and is not notarised. It is signed ad
  hoc, which only shows the files were not changed after the build. Apple has not checked it.
- The installer downloads over HTTPS only, with certificate checks your own curl settings
  cannot turn off, and compares the zip with the SHA-256 published next to it before it runs
  anything from the archive.
- The checksum guards the download only: it catches a damaged or truncated file. It does
  not prove who published the release, because the zip and its checksum come from the same
  GitHub release and the installer comes from this repository's `main` branch. Whoever can
  change those can change all of them.
- So installing AiNews means trusting this GitHub repository and its owner's account,
  nothing more. `main` and the release tags are protected against force pushes and deletion,
  and releases are built by the Release workflow from a tag.
- At run time AiNews talks only to its sources and to github.com for updates. It sends
  nothing about you, and treats everything it fetches as untrusted text.
