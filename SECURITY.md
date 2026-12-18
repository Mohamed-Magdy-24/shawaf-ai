# Security policy

Only the latest release of Shawaf AI is supported with security fixes.

Please do not open a public issue for a security problem. Use the GitHub
"Security" tab on this repository and open a private vulnerability report
(draft security advisory). Include steps to reproduce and the affected version.

Never commit .env files, keys, certificates, enrollment photos, evidence
media, or database dumps. CI runs a gitleaks secret scan on every push and
pull request; a finding must be rotated first, then removed from history.
