# Security

CloudShelf is built to run on a private network (a home LAN or a Tailscale tailnet), behind a bearer token. Don't expose it to the open internet.

- Every API call needs the token from `config.json`. The admin page has its own password file (mode 600).
- Cloud save sync only runs over HTTPS.
- CloudShelf serves only files under the library folders you configure. It never uploads your library anywhere.

## Reporting a problem

Email **support@sblocktechnologies.com** with "CloudShelf security" in the subject. Please don't open a public issue for a security bug. We answer within a week and credit you in the release notes if you like.
