# Security reporting

For a suspected vulnerability, use **Report a vulnerability** in the repository’s Security tab if the option is available. Otherwise open an issue asking the maintainer for a private reporting channel. Omit sensitive details from public issues.

In the private report, include the Blackbox commit or version, macOS or Linux version, affected adapter, observed impact and a minimal reproduction using generated data. Do not send credentials, raw sensor dumps, private backups, GPS tracks, hostnames, SSH configuration, device identifiers or signing material. If a credential was exposed, revoke it at its provider.

Use trusted equipment and files. Profiles store non-secret configuration locally and use Keychain for supported authentication fields. Treat raw payloads, Pi spools and private backups as sensitive. UDP is unauthenticated. A checksum detects a change to a database and cannot verify its publisher.
