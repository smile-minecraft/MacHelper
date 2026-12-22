# Security policy

## Supported versions

MacHelper is supported in its latest released version. There are no maintenance branches: once a
new version ships, the previous one stops receiving fixes, and the app's own update mechanism is
how a fix reaches an installation.

## Reporting a vulnerability

Please report security problems privately, through GitHub:

1. Open the repository on GitHub.
2. Go to the **Security** tab.
3. Choose **Report a vulnerability** and describe what you found.

That channel keeps the report visible only to the maintainers until a fix and an advisory are
ready. Please do not open a public issue, and do not attach a proof of concept to a discussion, a
pull request or a comment: all of those are public the moment they are created, and a public
report puts every installation at risk before a fix exists.

A useful report says which version of MacHelper and which macOS release you are on, what you
expected, what happened instead, and the shortest sequence of steps that reproduces it.
`machelper report --json` prints a diagnostic report with the user name, home path, host names,
IP and MAC addresses, e-mail addresses and serial numbers replaced by markers; read it once
yourself before attaching it.

## What counts as security-relevant

- **The root Helper.** MacHelper installs a privileged helper (`com.machelper.MacHelper.Helper`)
  as a LaunchDaemon and talks to it over XPC. Anything that lets a process the Helper should
  refuse make it act anyway — fan control past its safety limits, operations outside the
  allowlists it validates against, or work on behalf of a peer that is not MacHelper — is a
  vulnerability. The XPC peer check, the privileged-operation allowlists and the fan safety limits
  are the places to look.
- **What cleanup and uninstall may delete.** Removal follows allowlists of applications, paths
  and rules; it is never driven by an arbitrary path handed in at run time. A rule, a scope
  comparison or a symbolic link that lets a deletion reach outside the directory it was meant for,
  follow a link out of that directory, or delete something no allowlist names is a vulnerability.
- **The update mechanism.** MacHelper updates itself with Sparkle: the app reads a signed appcast
  and verifies the EdDSA signature of the feed and of the archive before anything is installed,
  over TLS. A way to make the app accept an unsigned or wrongly signed update, to point it at a
  different feed, or to install an update in a run the person did not authorize is a
  vulnerability.

The read-only monitoring pages, the tweaks engine, the Finder menu channel and the bundled
`machelper` command line tool matter too when a finding in them crosses one of the boundaries
above.

## Out of scope

- Anything that needs the attacker to already be signed in as the person using the Mac, or to
  hold an administrator account, unless MacHelper turns that access into something wider than it
  should be.
- Builds you modified yourself, including a disabled Hardened Runtime or a replaced signature.
- Hardening wishes without a demonstrated impact, such as a theoretical memory-safety concern
  with no reproducing crash and no reachable path.

## Third-party components

Sparkle, GRDB.swift, swift-argument-parser and the bundled pixel font are separate projects. If a
finding is in one of them, please report it upstream as well. The versions MacHelper ships and the
full text of each licence are in `App/Resources/ThirdPartyNotices.txt`, which the app shows under
Help → Acknowledgements.
