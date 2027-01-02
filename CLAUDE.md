# castor rules

castor is a tool in Zig 0.16 that will make a cloud account match the Starlark files that declare it. Today it formats,
checks and shows the files, builds the images in them, and compares the resources with those of an AWS emulator. It
creates six types of network resources, EBS snapshots and AMIs there, and cannot change or delete a resource of AWS
yet. It also has commands that attach an ISO image to a server through Redfish and start the server from it. It is a
general tool: it names no organization that uses it.

## Read before you change behaviour

- `REVIEW.md`, before you review a pull request or ask for a review: who reviews what, and what stops
  a merge.
- `README.md`, `docs/projects.md`, `docs/aws.md`, `docs/coreweave.md`, `docs/images.md`, `docs/iso_images.md`,
  `docs/disk_images.md`, `docs/redfish.md` and `docs/secrets.md`: what a file can declare.
- `src/resources/aws/aws.zig`, `src/resources/coreweave/coreweave.zig` and `src/resources/redfish/redfish.zig`: how the
  functions of each provider get their names.

## Non-negotiables

1. **castor offers the plain resources of a provider.** It has no function for a service or an environment. A
   person composes those in Starlark.
2. **castor only applies changes, builds images, and runs an action that a person names.** An action is something that a
   provider does once, such as the restart of a host. `castor apply` never runs one. castor has no rollouts, no health
   checks and no layers. It builds an image from finished files, and it runs no command inside that image. The only thing it
   compiles is the Linux kernel of `linux_kernel`, in a container with a pinned compiler.
3. **The state is never the truth.** The files say what must exist, and the provider says what exists. The state has only the
   lock, and the creates whose result castor may not know. castor works without it, and no person edits it.
4. **A mistake in a file is an error before any call to a provider**, with its position.
5. **No I/O, no clock and no random number in `src/`,** except in `src/main.zig`, `src/cli/` and `src/io/`.
   The lint rules `io` and `determinism` check it.
6. **Each list has a limit in `src/limits.zig`,** and its memory is allocated in `init`.
7. **castor uses only post-quantum cryptography, from `stdx.crypto`.** SHA-256 and HMAC are allowed.
   - Each TLS client sets `require_pq`, which refuses every key exchange except X25519MLKEM768.
   - castor makes no RSA, P-256 or Ed25519 signature. `stdx.crypto` cannot sign a file with ML-DSA yet, so a new kind of
     signature needs that first.
   - The certificate of a server can be RSA or ECDSA, because the owner of the server chooses it.
   - The lint rules `cryptography` and `classical-keys` refuse `std.crypto`, and the RSA and P-256 keys of `stdx.crypto`.
     They cannot see `require_pq`. They skip `src/io/boot_programs/`, for programs that run in the firmware, where
     `stdx.crypto` does not build. Such a program takes only SHA-256 from `std.crypto`.

   The owner agreed to two exceptions:
   - The signature of an ISO image or a disk image for Secure Boot is RSA, because the firmware of today checks RSA. Only
     `src/boot/PrivateKey.zig` makes it.
   - A file can name one BMC that may use another TLS 1.3 key exchange. The output of castor must then say so. The
     argument is `allow_classical_key_exchange` of `redfish.service`.

## Conventions

- A resource and an argument have the provider's own names, in lower case with underscores. The functions of AWS are in
  the module `aws`, such as `aws.vpc`, those of CoreWeave in `coreweave`, and those of Redfish in `redfish`.
- The files of each provider are in their own folder: `src/resources/aws/`, `src/resources/coreweave/` and
  `src/resources/redfish/`. They import nothing of another provider. A file directly in `src/resources/` holds no rule of
  one provider, and only `resource.zig` imports from the folders. The lint rule `provider-imports` checks the imports.
- A failure has the form of alondra's: `aws.vpc: for parameter cidr_block: ...`.
- A function and a `test` block have a cognitive complexity of 15 or less. Split it, and never raise the limit.
- A hand-written file has 500 lines or fewer.
- Use the standard term. Before you name a thing, look up its term at the provider. Make up a word only when no term exists.
- The prose of documents and comments is Simplified Technical English: short sentences, the active voice, no metaphor.
- A commit message is a Conventional Commit, with a subject of 72 columns or fewer and a body of 100 words or fewer
  that says why. It names no AI tool.
- A pull request that adds or changes a resource has an example of its use: a file in `examples/` for a real purpose, and
  the main lines of it in the description. An example that has the resource already is enough when it shows the change.
- Run `zig build test` before each commit.

## Ask before

- You change a function that files call, or a limit.
- You add a dependency.
- You add an exception to the rule of post-quantum cryptography.
- You weaken an assertion or a test.
