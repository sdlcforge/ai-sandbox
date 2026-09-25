# Stopped-instance drift consent policy

## Question

When `start`/`enter` targets a STOPPED instance whose composition has
drifted (host-state change like API key/plugin mount/volume-maps/
network.allow, or an explicit flag like --profile), what should happen?

Today:
- A stopped instance recreates silently, with no prompt.
- A running instance with detected drift prompts, and declining aborts with
  exit 1.

Recommended default (from the planning agent):
- (a) A stopped instance with any drift, explicit flags included, gets the
  same consent prompt as a running one. --yes and non-TTY runs still
  auto-confirm as today.
- (b) If the user declines on a stopped instance, start it as-is with
  `up -d --no-recreate --remove-orphans` and print a notice that the changes
  were not applied, rather than aborting.
- (c) If the user declines on a running instance, keep today's abort
  (exit 1), unchanged.

## Answer

Accept the recommended default (a)/(b)/(c) as stated above.
