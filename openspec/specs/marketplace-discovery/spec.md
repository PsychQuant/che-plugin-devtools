# marketplace-discovery Specification

## Purpose

Defines what `plugin-update` tells the user when a plugin is in no marketplace it found. It exists so a marketplace outside the searched range is reported with where the search looked and how to reach it.

## Requirements

### Requirement: The not-found message names the search root, the depth and MARKETPLACE_SEARCH_ROOT

When `plugin-update` Phase 0.1 aborts because the plugin is in no registered marketplace, the fence SHALL exit 1 and write to stderr, not stdout: the directory that was searched, the range searched (a repository at that directory itself or one to three levels below it, which is find depth 5 counting the manifest), and that a marketplace deeper or elsewhere is reached by setting `MARKETPLACE_SEARCH_ROOT` to a directory above it. The range stated SHALL match the range of `_marketplace_manifests` in `resolve-marketplace.sh`.

#### Scenario: the abort tells the user where it looked

- **WHEN** Phase 0.1 runs for a plugin that no marketplace under the search root lists
- **THEN** it exits 1 and its stderr contains the search root, the range, the find depth 5 and the name `MARKETPLACE_SEARCH_ROOT`, under bash and under zsh

##### Example: abort output of an unlisted plugin

- **GIVEN** `MARKETPLACE_SEARCH_ROOT` is a directory whose only marketplace does not list `ghost-plugin`
- **WHEN** the Phase 0.1 fence of `plugin-update` runs with `PLUGIN_NAME='ghost-plugin'`
- **THEN** it exits 1; its stderr contains that directory, `本身與底下一到三層的 repo`, `find 的深度 5` and `MARKETPLACE_SEARCH_ROOT`; its stdout contains none of them
