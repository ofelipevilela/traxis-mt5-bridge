# Security Policy

## Reporting

If you discover a security issue in the MT5 bridge, please report it privately to the maintainer instead of opening a public issue with exploit details.

## Secrets

Never commit:

- broker credentials
- bearer tokens
- API keys
- webhook secrets
- screenshots containing account numbers or balances

## Safe testing guidance

- use demo accounts whenever possible
- rotate any token that may have been exposed
- redact logs before sharing them publicly

## Scope

This repository contains only the public MT5 bridge layer. Findings related to private backend infrastructure should be reported privately and not disclosed in the repository.
