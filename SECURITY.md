# Security policy

## How to report a vulnerability

Use GitHub's private vulnerability reports: [open a report](https://github.com/c4milo/castor/security/advisories/new).
It stays private between you and the maintainer. Do not open a public issue or a pull request for a
vulnerability.

Say which commit you use, what an attacker can do, and how to reproduce it. Do not send a real AWS credential.

## What to expect

One maintainer runs this project. You get an answer within 7 days. Within 30 days you hear whether the
report is confirmed, is not a vulnerability, or needs more information. Advisories credit the reporter,
unless you decline.

## Supported versions

The latest commit of `main` gets fixes. There is no release yet.

## In scope

The program and the libraries in `src/` and `lib/`. For example:

- A Starlark file that makes castor read a file outside its folder, or write outside the folder of `castor build`.
- A Starlark file that crashes castor, or that passes a limit of [src/limits.zig](src/limits.zig).
- A security group or an IAM policy that allows more than the file says, with no error.
- An image that has a file or a setting that its declaration does not name.
- A secret or a signed header in the output, in an error, or in a request to the wrong host.

## Out of scope

- `build/`, `examples/`, `test/` and `tools/`, which are not part of the program.
- A file that opens something to the internet because it says so, such as a rule with `cidr_ip = "0.0.0.0/0"`.
- The programs that you put in an image.
