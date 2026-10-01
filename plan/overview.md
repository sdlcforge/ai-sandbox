# Migrate ai-sandbox to a single .flow/ ignore entry

## Purpose and scope

This is wave 2 (wave-2-migration) of the wave plan flow-ignore-canonicalization, delivered as the plan-group migrate-liquid-labs. Flow now treats `.flow/` as fully git-ignored; this plan migrates the `ai-sandbox` project to match. It is a single-project, single-task plan.

## Overview

Replace every flow-related ignore line in `.gitignore` with one canonical `.flow/` entry and untrack any `.flow` content that is currently tracked (`git rm -r --cached .flow`, files stay on disk). The work is a single small commit touching only `.gitignore` and the `.flow` untracking. Current state: line 5 `/.flow/` is the only flow line; replace it with the canonical entry; no `.flow` paths are tracked, so no `git rm --cached` is needed (confirm with `git ls-files .flow`).

## Phases

| Phase | Slug | Task | Tier |
|-------|------|------|------|
| 1 | flow-ignore-migrate | migrate-gitignore | sonnet-low |

## Risks

The main checkout is clean, so close-out should merge without owner action.
