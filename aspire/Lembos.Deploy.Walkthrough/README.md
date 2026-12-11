# The walkthrough

This folder runs the walkthrough that [lembos.dev](https://lembos.dev) documents, through the Portal of the quickstart
in `aspire/Lembos.Deploy.AppHost`, as one MSTest test driven by Playwright. It proves the walkthrough still works on
the platform release the chart installs, and it makes the walkthrough's screenshots.

It has nine chapters, in the order of the lembos.dev pages and each standing on the ones before it: from inviting a
person to a released component checked in the cluster its environment built. `Walkthrough.cs` lists them. What it
builds is the checkout slice of the Northwind sample, with the names and values the platform's seed gives it
(`Persistence/Seeding/Northwind.cs` and `BlueprintContracts.cs` in lembosproj/platform), so the walkthrough and the
sample show the same thing. Change one, change the other.

## Running it

It needs Docker, the .NET 10 SDK, the [Aspire CLI](https://aspire.dev), and Google Chrome, which it drives headless.

```shell
aspire/Lembos.Deploy.Walkthrough/run.sh --fresh      # aspire\Lembos.Deploy.Walkthrough\run.cmd --fresh on Windows
```

`--fresh` wipes the quickstart first (the emulated AWS account, what Floci started for it, and MailPit's inbox), then
starts it and waits for the platform to answer. The quickstart starts without the Northwind sample, which the
walkthrough's names would meet. Without `--fresh`, the test runs against the quickstart as it is. That
quickstart must be fresh, because the test creates every name it uses and a second run would meet the first one's;
the test then stops as inconclusive rather than failing half-way. Without a running quickstart it is inconclusive
too. Everything else it needs is read from the running quickstart.

It says where it is as it goes: each chapter with the time it starts and how long it took, each screen it captures,
and each wait for the platform, every half minute or so until it is done. The scripts run the test application
itself rather than `dotnet test`, which would hold that output back until the test ends.

`.github/workflows/walkthrough.yml` runs it on a fresh lab each night that `main` has moved since its last pass, and at
least once a week; a manual run always goes ahead. It runs on a standard GitHub runner, which has room for it in a
public repository but not in a private one. There, the `WALKTHROUGH_RUNNER` variable names a larger
runner. Each run keeps its screens and the app host's logs as its artifact for two weeks.

| Variable                      | What it changes                                                                                                                                                                       |
|-------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `WALKTHROUGH_SHOTS`           | Where the screens go; `artifacts/walkthrough` otherwise                                                                                                                               |
| `WALKTHROUGH_BROWSER_CHANNEL` | The browser: `chrome` (default), `chromium`, `msedge`. For `chromium`, build the test, then install it from this folder with `pwsh bin/Debug/net10.0/playwright.ps1 install chromium` |
| `WALKTHROUGH_HEADED`          | Set to watch it run                                                                                                                                                                   |
| `WALKTHROUGH_MAILPIT_URL`     | MailPit's web address, where Docker cannot say                                                                                                                                        |

## The screens

Each screen is captured twice, `<name>-light.png` and `<name>-dark.png`, at the 1747×1314 that lembos.dev's pages use.
They are copied by hand from `artifacts/walkthrough` to lembos.dev, which serves its own copies.
