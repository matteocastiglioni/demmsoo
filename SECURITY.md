# Security Policy

## Supported versions

Security fixes are provided for the latest released version of Demmsoo only.
Older versions are not maintained.

## Scope

In scope:

- `dispatcher.sh`, `build.sh`, `install.sh` and the generated shims;
- the curated tool registry under `tools/`;
- the CI and release scripts in this repository.

Out of scope:

- vulnerabilities in Docker Engine or the host operating system;
- vulnerabilities in third-party Docker images pulled from Docker Hub or other
  registries (report them to the image maintainer);
- vulnerabilities in tools run inside the containers (PHP, Node.js, Composer,
  ...);
- issues that require an already-compromised user session or local root access.

## Reporting a vulnerability

Please do not disclose security-related issues publicly.

Report privately using GitHub Private Vulnerability Reporting: go to the
repository's **Security** tab and click **Report a vulnerability**. This creates
a private advisory visible only to maintainers and provides a structured
workflow for triage, fix coordination, and CVE assignment.

You can also contact the maintainer at security@demmsoo.com.

Please include:

- a description of the issue and its impact;
- steps to reproduce, or a proof of concept;
- the affected version or commit;
- any suggested fix.

## What to expect

- Acknowledgement of the report within 3 working days.
- An initial assessment within 7 working days.
- A fix or mitigation target of 90 days from the report, coordinated with you
  before public disclosure.
- Credit in the advisory and release notes, unless you prefer to remain
  anonymous.

## Safe harbor

Good-faith security research conducted in accordance with this policy will not
be pursued legally by the maintainer. Do not access, modify, or delete data
belonging to others, and do not degrade the service.
