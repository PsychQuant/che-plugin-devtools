# marketplace-discovery Specification

## Purpose

Defines what `plugin-update` tells the user when no marketplace it found lists the plugin. It exists so a marketplace outside the searched range, which may well be registered, is reported with where the search looked, why it stopped there and how to reach it.

## Requirements

### Requirement: The not-found message names the search root, the depth and MARKETPLACE_SEARCH_ROOT

When `plugin-update` Phase 0.1 aborts because no marketplace found within the search range lists the plugin (a marketplace may be registered and still lie outside that range), the fence SHALL exit 1 and write to stderr, not stdout:

- a headline that says no marketplace found within the search range lists the plugin, not that the plugin is in no registered marketplace;
- the directory that was searched, printed with `printf '%s\n'` so that it keeps its backslashes under bash and under zsh;
- the range searched, stated as a rule over any directory names: a manifest at `<repo>/.claude-plugin/marketplace.json`, where `<repo>` is that directory itself or any directory one to three levels below it, which is find depth 5 counting the manifest;
- that directories named `.git`, `node_modules`, `.build` and `.venv` are not entered;
- why the search stops at that depth: going one level deeper would walk the whole tree one level further;
- that a marketplace outside the range is reached by setting `MARKETPLACE_SEARCH_ROOT` to that checkout itself (the directory that holds `.claude-plugin`) and running Step 0.1 again, and that a directory higher up also works only while the checkout is at most three levels below it;
- that the same `MARKETPLACE_SEARCH_ROOT` must stay set for every later block (for example in the environment Claude Code is started from), because each later block re-checks the Step 0.1 context with `load_plugin_ctx`, which rebuilds the marketplace index (`marketplace_index`) under `MARKETPLACE_SEARCH_ROOT` as set at that moment, `$HOME/Developer` when unset.

The range, the skipped names and the depth stated SHALL match `_marketplace_manifests` in `resolve-marketplace.sh`.

#### Scenario: the abort tells the user where it looked

- **WHEN** Phase 0.1 runs for a plugin that no marketplace under the search root lists
- **THEN** it exits 1 and its stderr contains the headline, the search root, the range, the find depth 5, the skipped directories, the reason for the depth and the instruction to set `MARKETPLACE_SEARCH_ROOT` to the checkout itself and rerun Step 0.1, and that the same value must stay set for every later block, under bash and under zsh

##### Example: abort output of an unlisted plugin

- **GIVEN** `MARKETPLACE_SEARCH_ROOT` is a directory whose only marketplace does not list `ghost-plugin`
- **WHEN** the Phase 0.1 fence of `plugin-update` runs with `PLUGIN_NAME='ghost-plugin'`
- **THEN** it exits 1; its stderr contains `搜尋範圍內找到的 marketplace 都沒有列出 plugin 'ghost-plugin'`, that directory, `本身與底下一到三層的 repo`, `<repo> 是根目錄本身或它底下一到三層的任何目錄（目錄名不拘（下列四種除外）`, `find 的深度 5`, `名為 .git、node_modules、.build、.venv 的目錄不進去`, `不讓 find 對整棵樹多走一層` and `把 MARKETPLACE_SEARCH_ROOT 設成那份 checkout 本身（含 .claude-plugin 的目錄）再跑 Step 0.1` and `同一個值必須在之後每個 block 都設著`; its stdout contains none of them

#### Scenario: the search root is printed as it is

- **WHEN** the search root contains a backslash
- **THEN** the abort prints the root with the backslash and the rest of the line after it, under bash and under zsh

##### Example: a backslash in the search root

- **GIVEN** `MARKETPLACE_SEARCH_ROOT` is an empty directory whose name contains `\c`
- **WHEN** the Phase 0.1 fence runs with `PLUGIN_NAME='ghost-plugin'`
- **THEN** it exits 1 and its stderr contains `搜尋範圍：<that directory, backslash included> 本身與底下一到三層的 repo`

#### Scenario: a marketplace outside the range resolves once MARKETPLACE_SEARCH_ROOT points at it

- **WHEN** a marketplace that lists the plugin lies deeper than the range and Phase 0.1 aborts, and the user then sets `MARKETPLACE_SEARCH_ROOT` as the abort says
- **THEN** Phase 0.1 resolves the plugin in that marketplace

##### Example: pointing MARKETPLACE_SEARCH_ROOT at the checkout

- **GIVEN** a marketplace `deep-mp` that lists `deepplug`, checked out four levels below a directory `D` (its manifest at find depth 6 from `D`)
- **WHEN** the Phase 0.1 fence runs with `PLUGIN_NAME='deepplug'` and `MARKETPLACE_SEARCH_ROOT` set to `D`, then to the checkout itself, then to the directory three levels above the checkout
- **THEN** the first run exits 1 with `搜尋範圍內找到的 marketplace 都沒有列出 plugin 'deepplug'`; the second and third exit 0 and print `→ Step 0.1 OK: marketplace=deep-mp`
