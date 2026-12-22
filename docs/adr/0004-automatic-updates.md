# ADR-0004: Updates come from the latest release; automatic updates are the owner's choice

- Status: accepted

## Context

node-runner runs as root on machines that belong to other people. Until 0.2.0 the only way to a newer version was
for someone with a shell on the machine to download it and run `upgrade`. Owners who lend a machine do not want to
log in for every release, and the repository's admins want fixes (a new runner pin, a package that jobs need, a
hardening change) to reach every node without asking each owner.

An update that installs itself is a standing permission: whoever can publish a release of this repository gets to run
code as root on the machine, without the owner seeing it first. Today that is anyone who controls the repository's
GitHub account. A checksum published next to the script proves that the download is complete and unchanged on the
way, not that the release is good; a signature from a key kept outside GitHub would prove more, but it needs a person
to sign every release by hand, which this project cannot promise yet.

An update can also go wrong part way: the machine is switched off, the network drops, the container's package update
fails. The node must keep serving jobs with what it had and finish the update later, without anyone stepping in.

## Decision

- `node-runner update` downloads `node-runner` and `node-runner.sha256` from the latest release
  (`releases/latest/download/`, which GitHub points at the newest release that is not a draft or a pre-release),
  through the node's proxy if it has one. It installs the script only if it matches the checksum, passes `bash -n`,
  declares a plain `MAJOR.MINOR.PATCH` version that is newer than the installed one (compared as numbers, never a
  downgrade), and runs (`version` prints that version). The version is read from the file with `sed`, never by
  running it.
- The installed script is kept as `node-runner.previous`; the new one replaces it with a rename, then runs
  `upgrade`, which waits for a running job, updates the container and starts the runner again. A paused node stays
  paused.
- If the container's update fails, the runner starts again with its previous setup, and the next `update` sees that
  the container is behind the installed script (its `UPKEEP`) and runs `upgrade` again.
- Automatic updates are off unless the owner turns them on (`install --auto-update on`, `set --auto-update on`). On,
  a systemd timer runs `node-runner update --auto` once a day at a random time in the four hours after midnight,
  catching up after the machine was off (`Persistent=true`). `--auto` does nothing when they are off, so a timer
  left behind by hand changes nothing. `set --auto-update off` and `uninstall` remove the timer and its service.
- Commands that change the node (`install`, `register`, `set`, `pause`, `upgrade`, `update` and the like) hold a
  lock (`/run/node-runner.lock`) while they run, so the daily update waits for the owner's command and the other way
  round; neither can overwrite the settings the other just saved. `update` keeps the lock through the `upgrade` it
  starts.
- The `release` workflow attaches both files to every release, whether it was published on GitHub's page or by a
  pushed tag. `NODE_RUNNER_RELEASES` points `update` somewhere else (a fork's releases, a mirror, or a test's
  `file://` directory).

## Consequences

- The README says what turning automatic updates on means, in those words: whoever can publish releases here can
  run code as root on the machine; `set --auto-update on` repeats it, and the help text points to the README.
  Owners decide; nothing turns it on for them.
- A release can reach every node with automatic updates within a day. A bad release reaches them as fast, so a
  release goes out only from a `main` whose end-to-end test passed, and a fix is a new, higher version: nodes never
  go back by themselves. An owner goes back with `node-runner.previous upgrade` after turning automatic updates off.
- An update restarts the container, which stops a job that the runner picked up in the moment between the idle check
  and the stop; GitHub reports that job as failed. The random time of day keeps this rare.
- Signing releases with a key outside GitHub is the next step if nodes come to serve people who should not have to
  trust this repository's account. It needs a new ADR: who holds the key, and how a node learns it.
- The end-to-end test publishes stand-in releases from the script under test (older, tampered, newer) and checks
  that only the newer one is installed, by the timer's own service, and that an unfinished update is finished.

## Amendment (0.6.0): a release publishes itself once CI has passed on main

The repository's owner asked for releases to go out without a step by hand. Until now a person published each one on
GitHub's release page (or pushed its tag), and kept the rule above that a release goes out only from a `main` whose
end-to-end test passed.

- The `release` workflow also runs when the `ci` workflow completes. If that run passed, on a push to this
  repository's `main`, and the script's version at that commit has no tag yet, it tags the commit `vX.Y.Z` and
  publishes the release with both files. A run for a pull request never publishes: it can come from a fork, from a
  branch of any name. A release published on GitHub's page, or a pushed tag, gets the files as before.
- The rule is now kept by the workflow: the release is the exact commit on which CI passed, both package sets'
  end-to-end tests included.
- Who can run code as root on nodes with automatic updates does not change: whoever controls `main` could always
  publish a release. What goes is the moment in which a person looks before a release goes out: a merge that raises
  the version reaches those nodes within a day. A merge that does not raise it is not published; it goes out with
  the next version.
- Tags and releases made with the workflow's own token start no other workflow (GitHub's rule against loops), so the
  run that makes the tag also attaches the files.
