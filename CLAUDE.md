# castor rules

castor is a tool in Zig 0.16 that will make a cloud account match the Starlark files that declare it. Today it formats,
checks and shows the files, builds the images in them, and compares the resources with those of an AWS emulator. It is a
general tool: it names no organization that uses it.

## Read before you change behaviour

- `REVIEW.md`, before you review a pull request or ask for a review: who reviews what, and what stops
  a merge.
- `README.md`, `docs/aws.md`, `docs/coreweave.md` and `docs/images.md`: what a file can declare.
- `src/resources/aws.zig` and `src/resources/coreweave/coreweave.zig`: how the functions of each provider get their names.

## Non-negotiables

1. **castor offers the plain resources of a provider.** It has no function for a service or an environment. A
   person composes those in Starlark.
2. **castor only applies changes and builds images.** It has no rollouts, no health checks and no layers. It builds an
   image from finished files: it compiles nothing, and it runs no command inside an image.
3. **There is no state file.**
4. **A mistake in a file is an error before any call to a provider**, with its position.
5. **No I/O, no clock and no random number in `src/`,** except in `src/main.zig`, `src/cli/` and `src/io/`.
   The lint rules `io` and `determinism` check it.
6. **Each list has a limit in `src/limits.zig`,** and its memory is allocated in `init`.

## Conventions

- A resource and an argument have the provider's own names, in lower case with underscores.
- A failure has the form of alondra's: `aws_vpc: for parameter cidr_block: ...`.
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
- You weaken an assertion or a test.
