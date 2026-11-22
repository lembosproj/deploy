# The walkthrough

This folder runs the walkthrough that [lembos.dev](https://lembos.dev) documents, through the Portal of the quickstart
in `aspire/Lembos.Deploy.AppHost`, as one MSTest test driven by Playwright. It proves the walkthrough still works on
the platform release the chart installs, and it makes the walkthrough's screenshots.

It has nine chapters, in the order of the lembos.dev page and each standing on the ones before it: from inviting a
person to a released component checked in the cluster. `Walkthrough.cs` lists them.

## Running it

It needs Docker, the .NET 10 SDK, the [Aspire CLI](https://aspire.dev), and Google Chrome, which it drives headless.

```shell
aspire/Lembos.Deploy.Walkthrough/run.sh --fresh
```

`--fresh` wipes the quickstart first (its cluster, its PostgreSQL and Redis data, and MailPit's inbox), then starts
it and waits for the platform to answer. Without `--fresh`, the test runs against the quickstart as it is. That
quickstart must be fresh, because the test creates every name it uses and a second run would meet the first one's;
the test then stops as inconclusive rather than failing half-way. Without a running quickstart it is inconclusive
too. Everything else it needs is read from the running quickstart.

| Variable                      | What it changes                                                                                                                                                                       |
|-------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `WALKTHROUGH_SHOTS`           | Where the screens go; `artifacts/walkthrough` otherwise                                                                                                                               |
| `WALKTHROUGH_BROWSER_CHANNEL` | The browser: `chrome` (default), `chromium`, `msedge`. For `chromium`, build the test, then install it from this folder with `pwsh bin/Debug/net10.0/playwright.ps1 install chromium` |
| `WALKTHROUGH_HEADED`          | Set to watch it run                                                                                                                                                                   |
| `WALKTHROUGH_MAILPIT_URL`     | MailPit's web address, where Docker cannot say                                                                                                                                        |

## The screens

Each screen is captured twice, `<name>-light.png` and `<name>-dark.png`, at the 1747×1314 that lembos.dev's pages use.
They are copied by hand from `artifacts/walkthrough` to lembos.dev, which serves its own copies.
