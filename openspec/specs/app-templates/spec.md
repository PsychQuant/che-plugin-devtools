# app-templates Specification

## Purpose

Provide reviewed starting files that app-* skills copy into an app, so that common features behave the same way in every project.

## Requirements

### Requirement: Template layout

Each template SHALL live in its own directory under the plugin's app template directory and SHALL include a README that states when to use it, which files to copy, what to adapt, and how to check the result. A catalog question that needs code SHALL name its template directory, and that directory SHALL exist.

#### Scenario: Catalog names a missing template

- **WHEN** the template test runs and a catalog entry names a directory that does not exist
- **THEN** the test fails and names the catalog key

---
### Requirement: Templates are safe to publish

Template files SHALL NOT contain absolute local paths, team identifiers, account names, credentials, or a real app's bundle identifier.

#### Scenario: Team identifier left in a template

- **WHEN** the template test runs and a template file contains a ten-character team identifier assignment
- **THEN** the test fails and names the file

---
### Requirement: Launch at login is off until the user turns it on

The launch-at-login template SHALL provide a settings toggle and SHALL NOT register the app without a user action.

#### Scenario: First launch

- **WHEN** an app that uses the template starts for the first time
- **THEN** no login item is registered and the toggle is off

---
### Requirement: Launch at login reflects the system state

The template SHALL use the `SMAppService.mainApp` status as the only source of the toggle state, SHALL NOT store a separate preference, and SHALL read the status again when the app becomes active.

#### Scenario: Turned off in System Settings

- **WHEN** the user turns the login item off in System Settings and returns to the app
- **THEN** the toggle shows off

---
### Requirement: Launch at login handles approval and location

When the status requires approval, the template SHALL offer a button that opens the Login Items settings. The toggle SHALL be enabled only when the app runs from an Applications folder. A failed registration SHALL show the error and SHALL leave the toggle at the system state.

#### Scenario: App runs from Downloads

- **WHEN** the app runs from the Downloads folder
- **THEN** the toggle is disabled and the text tells the user to move the app to the Applications folder

---
### Requirement: Templates compile

The launch-at-login template SHALL type-check for macOS 14 without project-specific code.

#### Scenario: Type check

- **WHEN** the template test type-checks the template sources with a macOS 14 target
- **THEN** the check reports no error
