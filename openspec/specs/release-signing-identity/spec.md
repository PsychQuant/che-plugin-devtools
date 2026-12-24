# release-signing-identity Specification

## Purpose

A new build keeps the permissions that users gave to the one before it, or the users are told that it does not.

## Requirements

### Requirement: The identity is compared the way macOS compares it

`signing-identity.sh` SHALL take the designated requirement of the earlier file and ask `codesign` whether every architecture of the new file satisfies it. It SHALL answer `same` (exit 0), `changed` (exit 3), `no-earlier` (exit 4: no earlier file, one signed ad-hoc, or a whole program or script without a signature) or `unknown` (exit 1). A question that could not be answered SHALL be `unknown`, never `same` or `no-earlier`: a file that is damaged, unreadable or not a program, and a failure of `codesign`, are such questions. With `changed` it SHALL print the steps a user has to take. A new file that satisfies the requirement but lacks an entitlement of the earlier one, or has less in it, in any architecture, SHALL be `changed` too, with the entitlement named; `get-task-allow` of a debug build does not count. `mcp-deploy` and `cli-deploy` SHALL run it against the last published release before they publish, and SHALL stop on `changed` and on `unknown`.

#### Scenario: A new build is compared with the last release

- **WHEN** a binary is about to be published
- **THEN** the answer decides whether the deployment goes on

##### Example: identities of two builds

| Earlier file | New file | Exit |
| ------------ | -------- | ---- |
| lasting, identifier A | lasting, identifier A | 0 |
| lasting, identifier A | lasting, identifier B | 3 |
| lasting, identifier A | ad-hoc | 3 |
| lasting, identifier A | one architecture A, the other B | 3 |
| ad-hoc | lasting, identifier A | 4 |
| none | lasting, identifier A | 4 |

##### Example: the earlier file cannot be read

- **GIVEN** an earlier file that was cut short, or a web page saved in its place
- **WHEN** the new binary is compared with it
- **THEN** the answer is `unknown` with exit 1

##### Example: the entitlements of the earlier file

- **GIVEN** an earlier file with `com.apple.security.automation.apple-events`
- **WHEN** a new file with the same requirement and without that entitlement is compared
- **THEN** the exit is 3 and the entitlement is named

##### Example: GitHub does not answer

- **GIVEN** the list of releases cannot be read
- **WHEN** the new binary is compared with the last release
- **THEN** the answer is `unknown` with exit 1, not "no release yet"

---
### Requirement: A local install keeps the identity or says it changed

`signing-identity.sh install` SHALL put the new file in place by a rename. It SHALL keep a valid signature as built. Without one it SHALL sign with `DEVELOPER_ID` when that is set and ad-hoc otherwise, under the identifier of the file installed before; signed with `DEVELOPER_ID`, a build without entitlements gets those of that file. After the install it SHALL compare with the file installed before and print the steps when the identity changed. When it cannot sign or copy, or the target is a link, it SHALL leave the earlier file as it was and say so. No skill SHALL sign a file in `~/bin` ad-hoc by any other way; the `install` recipe that `mcp-sign-pipeline` writes into a project does the same with the fixed identifier, because the project cannot call this script.

#### Scenario: A build is installed over an earlier one

- **WHEN** a file already stands at the target
- **THEN** the user learns whether its permissions still apply

##### Example: an unsigned build without a certificate

- **GIVEN** a file with a lasting identity at the target, and no `DEVELOPER_ID`
- **WHEN** an unsigned build is installed
- **THEN** it is signed ad-hoc under the same identifier, installed, and the answer is `changed` with the steps

##### Example: signing fails

- **GIVEN** a `DEVELOPER_ID` that is not in the keychain
- **WHEN** an unsigned build is installed
- **THEN** the exit is 1 and the earlier file is unchanged

---
### Requirement: The signing template uses one fixed identifier

The signing script that `mcp-sign-pipeline` writes SHALL pass `--identifier` with one value set at installation, and SHALL refuse to sign while the placeholder is still there.

#### Scenario: The script is run

- **WHEN** a release binary is signed
- **THEN** its identifier does not depend on the file name or on how it was built

##### Example: the placeholder was not replaced

- **GIVEN** the script as it stands in the template
- **WHEN** it is run
- **THEN** it exits 1 and names the identifier as missing
