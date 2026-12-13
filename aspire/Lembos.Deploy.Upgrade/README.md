# The upgrade test

This folder checks that an installation upgraded from the last release to this checkout keeps everything it held. It
uses the lab in `aspire/Lembos.Deploy.AppHost`: Floci's AWS account, and the install of the chart into it.

1. **The release.** The lab installs the newest release tag before this commit, as a person who installed it has it:
   that tag's example and module, its lab settings, and the chart it published, with the Northwind sample turned on.
   The sample seeds an organization, a catalog, blueprints and credentials, and builds its sandbox environment in
   the lab's account. Its production environment waits for an approval, as the sample's production guard requires.
2. **The first check** waits until no work holds a placement, except work that waits for an approval. Then it
   records what the installation holds: every entity the API lists, how each placement stands, what each
   credential's and execution target's check answers, a refresh token, and the browser's session.
3. **The upgrade.** The lab applies this checkout over it, as every start applies: `terraform apply`, which upgrades
   the Helm release.
4. **The second check** compares.

| What it finds after the upgrade                                         | What that shows was kept                                   |
|-------------------------------------------------------------------------|------------------------------------------------------------|
| Every workload of the chart ready, at a new revision of the release     | The services started, and migrated their databases         |
| The same entities, with the same names, versions and owners             | The data                                                   |
| The refresh token and the browser session from before still sign in     | Identity's and the Portal's keys                           |
| The administrator still signs in with their password                    | Identity's users                                           |
| Each check answering as it did before                                   | The secrets, which are encrypted at rest, still readable   |
| Each placement standing as it stood, held work still held               | What the Orchestrator built, and the work it holds         |

A failure lists each thing lost or changed by its name, or each workload that did not start, with what its
containers last did and the end of the log of one that stopped.

The checks read the API with fields that 1.0.0 published and every 1.x release keeps, so the same reading works on
both sides of the upgrade. A later release may hold more than the one before, such as a new built-in role: only what
was there before is compared. The API is signed in to as a person's own script signs in, with the `lembos-cli` client
and the device flow, approved in the browser.

## Running it

It needs what the walkthrough needs: Docker with room for the lab, the .NET 10 SDK, the
[Aspire CLI](https://aspire.dev), Google Chrome, and `jq`. It also needs the release tags (`git fetch --tags`).

```shell
aspire/Lembos.Deploy.Upgrade/run.sh            # aspire\Lembos.Deploy.Upgrade\run.cmd on Windows
aspire/Lembos.Deploy.Upgrade/run.sh v1.0.5     # from that release instead of the newest one
```

It makes the lab anew first, as `scripts/lab-reset.sh` does, so whatever the lab held is gone. The release it installs
first is written to `aspire/Lembos.Deploy.AppHost/lembos-install/override/`, which `lembos-install/run.sh` reads in
place of this checkout; the script removes the folder when it ends, and the next start installs this checkout again.
What the first check records goes to `artifacts/upgrade`, or to `UPGRADE_STATE`. It holds a refresh token for the
lab's administrator, so keep it on the machine.

The `Upgrade` workflow runs it when the chart's `appVersion` moves, in a pull request or in a push to `main`, and every
week.
