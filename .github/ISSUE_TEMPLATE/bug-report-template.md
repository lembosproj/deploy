---
name: Bug report
about: Report a bug or issue.
title: ''
labels: bug
assignees: ''

---

## Description

Provide a clear and concise description of the issue.

## Steps to Reproduce

1. List the steps to reproduce the issue.
2. Include any relevant details or configurations.

## Expected Behavior

Describe what you expected to happen.

## Actual Behavior

Describe what actually happened.

## Screenshots/Logs

If applicable, add screenshots or logs to help explain the issue.

## Environment

- Chart version and `appVersion`:
- Kubernetes version and distribution:
- Helm or Argo CD version:
- `installMode`, and each dependency's `mode`:
- Ingress controller or Gateway:
- The values you installed with, secrets removed:
- For the app host: Docker's CPUs and memory, and the Aspire CLI version:

A fault in a Lembos service itself, rather than in how this chart installs it, belongs in
[lembosproj/platform](https://github.com/lembosproj/platform/issues).

## Additional Context

Add any other context about the problem here.
