<!-- markdownlint-disable-file MD041 -- the template becomes the start of a PR body, which needs no title of its own -->
## Summary

What changes, and why. Give the pull request a conventional title (`feat:`, `fix:`, `perf:`, `refactor:`, `docs:`,
`chore:`) followed by a clear description: on a squash merge the title is the commit, and its prefix decides whether
the chart is released. A breaking change says `BREAKING CHANGE:` in the commit body's footer.

- [ ] **CLA Signed**: I have read and agree to the [Lembos Contributor License Agreement](https://github.com/lembosproj/deploy/blob/main/CLA.md) and I understand that my contributions are licensed under the terms of the Project.

## Related issues

- Resolves #...

## Checklist

- [ ] The `Chart` workflow's checks pass locally (CONTRIBUTING lists them).
- [ ] A new refusal has a case in `scripts/test-refusals.sh`, and a changed alert has one in `ci/alerts/rules.test.yaml`.
- [ ] A value added or changed is described in `values.yaml` and `values.schema.json`, and in the chart README when it
  changes the shape of an install.
- [ ] The `platform` section changes only through `scripts/sync-platform-schema.sh`.
- [ ] `Chart.yaml` and `Chart.lock` move together.
