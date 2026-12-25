# app-direct-distribution Specification

## Purpose

Deliver a macOS app outside the App Store as a signed, notarized download, and prove that the published file is the one that was built.

## Requirements

### Requirement: Platform and decision checks come first

`app-deploy` SHALL stop before building when the app does not support macOS, when the `distribution` decision does not include `github-release`, or when a recorded decision disagrees with the code. It SHALL ask undecided questions and record the answers before it continues.

#### Scenario: iOS-only project

- **WHEN** `app-deploy` runs in a project that supports only iOS
- **THEN** it stops before building and names `app-testflight`

#### Scenario: Launch at login was chosen but is missing

- **WHEN** `launch_at_login` is `true` and the code has no login item service
- **THEN** it stops before signing and names the template that provides the feature

---
### Requirement: Outgoing actions need authorization

`app-deploy` SHALL submit to notarization and SHALL publish a release only when the user's current request names that action or the user confirms it after seeing the version, the file and the destination. A request to build or test SHALL NOT count as authorization.

#### Scenario: Request to test only

- **WHEN** the user asks to test the packaging
- **THEN** nothing is submitted to Apple and no release is created

---
### Requirement: Sign from the inside out

The signing tool SHALL check the architectures of every item before it signs any of them, SHALL sign nested code before the enclosing app, SHALL apply each item's own identifier and entitlements, and SHALL use the hardened runtime and a secure timestamp. It SHALL reject a manifest that lists an app before its nested items. It SHALL list the entitlements of every signed item.

#### Scenario: Sandbox was lost

- **WHEN** an app is signed without the entitlements that its build produced
- **THEN** the result shows that the item has no entitlements

#### Scenario: One item lacks an architecture

- **WHEN** the manifest requires arm64 and x86_64 and one item has only arm64
- **THEN** the tool exits with code 5, names the item, and signs nothing

#### Scenario: App listed before its helper

- **WHEN** `Example.app` precedes `Example.app/Contents/Helpers/tool` in the manifest
- **THEN** the tool exits with code 2 and signs nothing

---
### Requirement: Notarize once and staple

The notarization tool SHALL submit one archive for the whole release, SHALL staple the ticket to each app after acceptance, and SHALL create the published ZIP after stapling. It SHALL report that standalone executables cannot carry a ticket.

#### Scenario: Apple rejects the submission

- **WHEN** the submission status is not accepted
- **THEN** the tool exits with code 5, prints the reasons from the notarization log, and creates no output ZIP

---
### Requirement: Resume an interrupted submission

The notarization tool SHALL store the submission identifier with the archive digest as soon as the submission is known. A later run with the same digest SHALL wait for that submission and SHALL NOT submit again.

#### Scenario: Run again after an interruption

- **WHEN** the tool was interrupted while waiting and runs again with the same archive
- **THEN** it queries the stored submission and makes no new submission

---
### Requirement: Verify a download without opening it

`verify-zip` SHALL check the SHA-256 value before extraction, SHALL reject unsafe paths, symbolic links, unsupported ZIP features and more than one top-level app, and SHALL check the bundle identifier, version, team, signature, ticket and Gatekeeper result. It SHALL NOT launch the content.

#### Scenario: Rejected archives

- **WHEN** `verify-zip` receives an archive from the table
- **THEN** it exits with code 5 and extracts nothing outside its private temporary directory

##### Example: rejection reasons

| Archive | Reason |
|---|---|
| digest differs from the expected value | digest mismatch |
| entry named `../outside` | unsafe path |
| entry is a symbolic link | unsupported entry type |
| `A.app` and `B.app` at the top level | more than one top-level item |
| ZIP64 or encrypted entry | unsupported ZIP feature |

#### Scenario: Nested app does not match

- **WHEN** a nested app path is given and its bundle identifier differs from the expected value
- **THEN** the tool exits with code 5 and names the nested app

---
### Requirement: Tag matches the built version

`app-deploy` SHALL require a clean work tree and an `x.y.z` marketing version, and SHALL create the tag through the shared release tag script. In a repository with more than one app the tag SHALL include the app name.

#### Scenario: Version has two parts

- **WHEN** the marketing version is `1.0`
- **THEN** `app-deploy` stops before building and asks for a three-part version

#### Scenario: Two apps in one repository

- **WHEN** the app `mac-link` at version `0.2.0` is released from a repository with two apps
- **THEN** the tag is `mac-link-v0.2.0`

---
### Requirement: Check the published file

After publishing, `app-deploy` SHALL download the public file again and SHALL compare it with the built file. It SHALL report each check as passed, failed or not run.

#### Scenario: Download differs

- **WHEN** the downloaded file has a different SHA-256 value
- **THEN** the skill reports the release as failed and does not publish a second release

---
### Requirement: Follow an existing release script

When the project already has a release script, `app-deploy` SHALL run that script instead of its own signing steps, and SHALL still perform the decision checks, the authorization check and the check of the published file.

#### Scenario: Project produces a DMG

- **WHEN** the project's script produces a DMG
- **THEN** the skill reports that ZIP verification does not apply and lists the signature, ticket and Gatekeeper results for the DMG
