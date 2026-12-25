# app-testflight-upload Specification

## Purpose

Upload an iOS or macOS app build to App Store Connect and confirm that it finished processing, so that it is ready for TestFlight testing.

## Requirements

### Requirement: Decision checks before the upload

`app-testflight` SHALL ask undecided questions and record the answers, SHALL stop when `distribution` does not include `testflight`, and SHALL stop when a recorded decision disagrees with the code.

#### Scenario: App is not meant for TestFlight

- **WHEN** `distribution` is `["github-release"]`
- **THEN** the skill stops before building and names the recorded reason

---
### Requirement: Regenerate the project

When the app root holds `project.yml`, `app-testflight` SHALL regenerate the Xcode project before it reads the version. When regeneration changes tracked files, it SHALL show the changes and SHALL wait for the user.

#### Scenario: Version changed only in project.yml

- **WHEN** `project.yml` has a newer version than the generated project
- **THEN** the project is regenerated and the changed files are shown before the build starts

---
### Requirement: Preflight

`preflight` SHALL check the marketing version, the build number, the encryption declaration and the API key before any archive is created. The build number SHALL be greater than the highest build number already uploaded for the same app and platform. It SHALL NOT change the project.

#### Scenario: Build number comparison

- **WHEN** `preflight` compares the project's build number with App Store Connect
- **THEN** the result follows the table

##### Example: highest uploaded build and project build

| Highest uploaded | Project | Exit code | Next build shown |
|---|---|---|---|
| none | 1 | 0 | none |
| 36 | 37 | 0 | none |
| 36 | 36 | 5 | 37 |
| 9 | 10 | 0 | none |

#### Scenario: App Store Connect cannot be reached

- **WHEN** the query fails
- **THEN** the exit code is 6 and the build number is not reported as valid

---
### Requirement: Export one inspected file

`export` SHALL write to an empty directory, SHALL place the system tools before other tools in the search path, SHALL disable automatic build number changes, and SHALL produce exactly one `.ipa` for iOS or one `.pkg` for macOS. It SHALL compare the bundle identifier, version and build number in the archive with the project.

#### Scenario: Output directory holds an older file

- **WHEN** the output directory already holds an `.ipa` file
- **THEN** the exit code is 2 and no archive is created

---
### Requirement: Upload needs authorization

`app-testflight` SHALL upload only when the user's current request names the upload or the user confirms it after seeing the app, version, build number and platform. The upload tool SHALL reject a file whose SHA-256 value differs from the exported file.

#### Scenario: Request to check only

- **WHEN** the user asks whether the app is ready for TestFlight
- **THEN** the skill reports the preflight result and uploads nothing

#### Scenario: File changed after the export

- **WHEN** the file's SHA-256 value differs from the given value
- **THEN** the upload does not start

---
### Requirement: Accepted means a clear answer

The upload tool SHALL report acceptance only when the upload command succeeds and its output holds an explicit success message without an error. It SHALL exit with code 6 when the output does not decide the result.

#### Scenario: Upload command exits with 0 after an authentication error

- **WHEN** the upload command exits with code 0 and prints an authentication error
- **THEN** the exit code is 6 and the upload is not reported as accepted

---
### Requirement: Uncertain uploads are not repeated

When the upload result is unknown, the skill SHALL query App Store Connect for that build number before any new attempt.

#### Scenario: Connection lost during the upload

- **WHEN** the upload tool exits with code 6 and App Store Connect lists the build number
- **THEN** the skill continues with the processing status and does not upload again

---
### Requirement: Wait for processing

The skill SHALL report success only when App Store Connect reports the build as valid. A timeout SHALL be reported as still processing and SHALL NOT be reported as a failure or a success.

#### Scenario: Still processing after the wait

- **WHEN** the build is still processing after the wait limit
- **THEN** the exit code is 7 and the skill gives the command that checks the status later

---
### Requirement: Credentials stay out of commands and logs

The tool SHALL read the API key from a file named by the environment and SHALL NOT accept a password or key content as an argument. Output SHALL NOT include the key content or the generated token.

#### Scenario: Request is rejected

- **WHEN** App Store Connect answers with an authentication error
- **THEN** the message names the key identifier and contains neither the token nor the key content

---
### Requirement: macOS support is stated accurately

Until a macOS upload has succeeded with this skill, the skill SHALL state before a macOS upload that this path is unverified.

#### Scenario: First macOS upload

- **WHEN** the user requests a TestFlight upload for the macOS version
- **THEN** the skill states that the macOS path is unverified before it asks for confirmation
