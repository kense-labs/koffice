# kcli 1.0.0

Vendored from [Kense Labs kcli v1.0.0](https://github.com/kense-labs/kcli/tree/v1.0.0) under the included [MIT license](LICENSE). KOffice builds offline from the library facade and its imported K source modules. The root project owns the dependency lock. The upstream examples, tests, build manifest and verification tooling are outside this source snapshot.

## Local change

In `packages/kcli/src/core/completion.k`, the Bash completion function copies the argument array before setting `IFS` to a newline. Bash 3.2 otherwise joins multiple words into a single argument during the local array assignment. The `__complete` protocol is unchanged.
