# Integration Coverage For Declared Mounts

## Purpose and scope

Prove the declared-mounts mechanism end-to-end against a real container — the assertion that
distinguishes the new field from the existing `:ro` marketplace auto-mount, and the concrete reason
this phase's mechanism (unlike the existing one) makes `11-flow-tools-provision`-style in-checkout
writes work.

## Requirements

New spec under `test/integration/`, modeled on the existing `add_host_spec.sh` /
`network_allow_spec.sh` conventions, using the staged-`HOME` support harness. Must assert:

- A profile-declared mount is present inside a running container at the expected path.
- The mount is genuinely writable (write a file from inside the container and confirm it persists /
  is visible from the host, or vice versa, per the mount's declared read-write mode).
- A read-only-declared mount correctly fails a write attempt from inside the container.
- Depends on tasks 002 and 003 (needs both the installer output and the compose-override emission
  working together).

## Validation

- `make test.integration` passes, including the new spec.
- The read-write and read-only cases are both exercised and both assert the correct (opposite)
  outcome.

## References

- [Phase summary](../phases/profile-declared-mounts.md)
- Existing `test/integration/add_host_spec.sh` / `network_allow_spec.sh` as structural precedent
