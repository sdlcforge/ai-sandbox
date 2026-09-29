# Ack Scoping Decision

## Purpose and scope

Holds the open user decision for followup rmXZ item (3): whether acknowledgements recorded with `--allow-plugin <id>` should stay keyed by the bare item id, or be bound more tightly. The manager records the user's answer under [Answer](#answer) before re-invocation. Two parts of item (3) are already decided in [planner decisions](./planner-decisions.md) and do not depend on this answer: ignoring a non-absolute `XDG_CONFIG_HOME`, and not adding a lock.

## Context

The acknowledgement store is `${XDG_CONFIG_HOME:-$HOME/.config}/ai-sandbox/allowed-plugins`, one id per line. A plugin's id is its bare name, e.g. `foo`, not `foo@mkt`. As a result, an acknowledgement:

- survives a version upgrade that adds new runtime capabilities (e.g. a plugin that had only `mcp` gains `hooks` and `bin`), and
- also covers a same-named plugin from a different marketplace.

Acknowledgements only suppress the `unknown` warning. They never lift a denial or a refusal. Changing the id grammar changes the user-facing `--allow-plugin` syntax, the warning text, README, and existing store files.

## Question

How should acknowledgements be scoped?

- **(a) Keep bare-name ids and document the scope (recommended).** State in `--help`, README, and the code comment that an acknowledgement covers the name across versions and marketplaces. No format change.
- **(b) Bind to marketplace and capabilities, keeping the CLI grammar.** `--allow-plugin foo` stays the input, but the store records `foo`, the resolved `foo@mkt` key, and the capability list at acknowledgement time. The acknowledgement matches only while the key and capabilities are unchanged, so the warning returns after a capability change. Legacy bare-id lines keep matching as they do today. Moderate change to the store format and reader.
- **(c) Change the id grammar to `name@marketplace` for plugins.** This is breaking: existing bare entries would need either a compatibility rule or re-acknowledgement.

## Answer

(b) Keep the `--allow-plugin <name>` input, but bind the stored ack to name@marketplace plus capabilities so it re-warns after a capability change; legacy lines still match.
