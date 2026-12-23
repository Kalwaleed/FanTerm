# Security

FanTerm has a helper that runs as root, so a security fault matters.

## Report a vulnerability

Do not open a public issue for a security fault. Use the private form of GitHub:

1. Open the **Security** tab of this repository.
2. Choose **Report a vulnerability**.

Only the maintainer sees the report. Please give the FanTerm build, the Mac model, the macOS version, and the steps that show the fault.

If the **Report a vulnerability** button is not there, open an issue that says only that you have a security report, with no details, and wait for an answer.

## What counts

- A program that is not the signed FanTerm app can make the helper write a fan speed.
- A fault that keeps the fans at a manual speed when the helper should return them to Automatic.
- A fault that lets a user without administrator rights run code as root.

A problem that is not a security fault goes into a normal [issue](../../issues).

## Supported builds

Only the newest build on the [Releases](../../releases) page gets fixes.
