# Security

Please report vulnerabilities privately through GitHub: the repository's **Security** tab → **Report a vulnerability**,
or email hello@newitools.app. Don't open a public issue for a security problem.

Include what you found, how to reproduce it, and the affected version or commit. We'll acknowledge the report as soon as we
can and credit you in the fix unless you'd rather not be named.

In scope: the iPhone link (pairing, encryption, files and clipboard over the local network, `Link/`), the Keychain items
Halo keeps, the agent-alert inbox folder, the distributed notifications Halo listens to, the Closed Lid option (it runs
`sudo -n pmset` through a rule you add yourself) and the Updates installer (signature and notarization checks). Halo has no
servers, so there is no hosted service to test.
