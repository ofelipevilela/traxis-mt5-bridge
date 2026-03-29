# Contributing

Thanks for your interest in improving the Traxis MT5 Bridge.

## What we welcome

- bug reports
- broker compatibility notes
- MT5 event edge cases
- logging and observability improvements
- documentation clarifications
- transport reliability fixes

## Before opening a PR

1. Keep changes focused on the bridge layer.
2. Do not include secrets, credentials, or real account data.
3. Prefer small PRs with a clear problem statement.
4. Document any broker-specific behavior you observed.

## Good issue reports include

- MT5 build number
- broker/server name
- expected behavior
- actual behavior
- log snippet with secrets removed
- reproduction steps

## Scope boundary

This repository is for the MT5 bridge and public integration contract. Private dashboard features and commercial infrastructure are intentionally out of scope.
